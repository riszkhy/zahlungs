defmodule Zahlungs.Promotions do
  @moduledoc """
  Promotions: a percent or rupiah discount, or "buy X, get Y free", on products
  or categories, or a discount on the whole note from a minimum spend on; for a
  range of store-local dates, in all stores or chosen ones.
  Only an admin manages them.

  A sale line gets at most one promotion, by the rule in `Promotions.Rule`;
  consignment products never get one. The cashier screen and
  `Zahlungs.Sales.create_sale/3` use the same `apply/2`, and the sale works it
  out again in its own transaction, so a screen can't set a price.

  Also here: the limit on a cashier's manual discount, per organization.
  """

  import Ecto.Query, warn: false
  # apply/2 below is this module's: the promotion rule.
  import Kernel, except: [apply: 2]

  alias Zahlungs.Accounts.User
  alias Zahlungs.Catalog.{Category, Product}
  alias Zahlungs.Organizations.Organization
  alias Zahlungs.Promotions.{Promotion, PromotionStore, PromotionTarget, Rule, Spend}
  alias Zahlungs.{LocalTime, Repo}
  alias Zahlungs.Stores.Store

  @doc """
  The organization's promotions, latest first, as `%{promotion, status}`:
  `:running`, `:scheduled`, `:ended` or `:inactive`, by today's date.
  """
  def list_promotions do
    today = LocalTime.today(nil)

    Promotion
    |> order_by(desc: :starts_on, desc: :id)
    |> preload(targets: [:product, :category], stores: :store)
    |> Repo.all()
    |> Enum.map(&%{promotion: &1, status: status(&1, today)})
  end

  defp status(%Promotion{active: false}, _today), do: :inactive

  defp status(promotion, today) do
    cond do
      Date.before?(today, promotion.starts_on) -> :scheduled
      Date.after?(today, promotion.ends_on) -> :ended
      true -> :running
    end
  end

  @doc "A promotion of the current organization, its target and store ids filled in."
  def get_promotion!(id) do
    Promotion
    |> Repo.get!(id)
    |> Repo.preload([:stores, targets: [:product, :category]])
    |> fill_ids()
  end

  defp fill_ids(%Promotion{} = promotion) do
    %{
      promotion
      | product_ids: for(%{product_id: id} <- promotion.targets, id, do: id),
        category_ids: for(%{category_id: id} <- promotion.targets, id, do: id),
        store_ids: Enum.map(promotion.stores, & &1.store_id)
    }
  end

  @doc "A changeset for the promotion form."
  def change_promotion(%Promotion{} = promotion, attrs \\ %{}),
    do: Promotion.changeset(promotion, attrs)

  @doc """
  Creates a promotion with its targets (`product_ids`, `category_ids`) and,
  when not `all_stores`, its `store_ids`. Admins only.
  """
  def create_promotion(%User{role: "admin"} = user, attrs) do
    Repo.put_org_id(user.organization_id)
    save(%Promotion{}, attrs)
  end

  def create_promotion(_user, _attrs), do: {:error, :unauthorized}

  @doc "Changes a promotion; its targets and stores are replaced. Admins only."
  def update_promotion(%User{role: "admin"} = user, %Promotion{} = promotion, attrs) do
    Repo.put_org_id(user.organization_id)
    save(get_promotion!(promotion.id), attrs)
  end

  def update_promotion(_user, _promotion, _attrs), do: {:error, :unauthorized}

  @doc "Turns a promotion on or off. Admins only."
  def set_active(%User{role: "admin"} = user, %Promotion{} = promotion, active?),
    do: update_promotion(user, promotion, %{active: active?})

  def set_active(_user, _promotion, _active?), do: {:error, :unauthorized}

  defp save(promotion, attrs) do
    changeset =
      promotion
      |> Promotion.changeset(attrs)
      |> owned(:product_ids, Product)
      |> owned(:category_ids, Category)
      |> owned(:store_ids, Store)

    Repo.transaction(fn ->
      case Repo.insert_or_update(changeset) do
        {:ok, saved} -> replace_links(saved, promotion)
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  # Ids from the form must be rows of the current organization (the Repo
  # guard filters these queries to it).
  defp owned(changeset, field, schema) do
    ids = Ecto.Changeset.get_field(changeset, field) |> Enum.uniq()
    found = Repo.all(from r in schema, where: r.id in ^ids, select: r.id)

    if length(found) == length(ids),
      do: Ecto.Changeset.put_change(changeset, field, ids),
      else: Ecto.Changeset.add_error(changeset, field, "tidak ditemukan")
  end

  # Old links are deleted by their own ids (loaded with the promotion), never
  # by promotion_id: under REPEATABLE READ that would gap-lock the index, and
  # two admins saving at once would deadlock on the inserts that follow. A new
  # promotion has none to delete.
  defp replace_links(%Promotion{id: id} = promotion, previous) do
    delete_ids(PromotionTarget, loaded(previous.targets))
    delete_ids(PromotionStore, loaded(previous.stores))

    targets =
      Enum.map(promotion.product_ids, &%{promotion_id: id, product_id: &1}) ++
        Enum.map(promotion.category_ids, &%{promotion_id: id, category_id: &1})

    Repo.insert_all(PromotionTarget, targets)

    unless promotion.all_stores do
      Repo.insert_all(
        PromotionStore,
        Enum.map(promotion.store_ids, &%{promotion_id: id, store_id: &1})
      )
    end

    promotion
  end

  defp loaded(%Ecto.Association.NotLoaded{}), do: []
  defp loaded(rows), do: Enum.map(rows, & &1.id)

  defp delete_ids(_schema, []), do: :ok
  defp delete_ids(schema, ids), do: Repo.delete_all(from r in schema, where: r.id in ^ids)

  @doc """
  The promotions running in `store` on the store-local `date` (both ends of a
  promotion's range included), with their targets, oldest first. Without a
  store, only those for all stores.
  """
  def active_for(store, %Date{} = date) do
    # Without a store no promotion_stores row can match (store id 0).
    store_id = (store && store.id) || 0

    in_store =
      from s in PromotionStore, where: s.store_id == ^store_id, select: s.promotion_id

    Repo.all(
      from p in Promotion,
        where:
          p.active and p.starts_on <= ^date and p.ends_on >= ^date and
            (p.all_stores or p.id in subquery(in_store)),
        order_by: p.id,
        preload: :targets
    )
  end

  @doc """
  Gives each line of a cart (`%{product: %{id, category_id, consignment},
  quantity, unit_price}`) its promotion: `discount`, `promotion_id`,
  `promotion_name` (0, nil, nil without one). Always hand it the whole cart:
  "buy X, get Y free" counts all of it. The rule itself: `Zahlungs.Promotions.Rule`.
  """
  defdelegate apply(lines, promotions), to: Rule

  @doc """
  What to tell the cashier about a cart: `[%{promotion_id, offer, add, line}]`,
  the "buy X, get Y free" promotions of which only the free ones are missing
  ("Beli 2 gratis 1", 1 more of `line`, one of `lines`). A line may give its
  `:stock`. Not when the note would then miss its minimum spend and cost more:
  that isn't free. Pure, like `apply/2`.
  """
  def reminders(lines, promotions) do
    now = to_pay(lines, promotions)

    lines
    |> Rule.reminders(promotions)
    |> Enum.reject(fn %{add: add, line: line} ->
      place = Enum.find_index(lines, &(&1 == line))
      more = List.update_at(lines, place, &%{&1 | quantity: &1.quantity + add})
      Decimal.gt?(to_pay(more, promotions), now)
    end)
  end

  # What a cart costs after all its promotions.
  defp to_pay(lines, promotions) do
    {lines, %{spend_discount: off}} = lines |> Rule.apply(promotions) |> Spend.spend(promotions)

    Enum.reduce(lines, Decimal.negate(off), fn line, sum ->
      line.unit_price
      |> Decimal.mult(line.quantity)
      |> Decimal.sub(line.discount)
      |> Decimal.add(sum)
    end)
  end

  @doc """
  What a minimum-spend promotion takes off a cart that `apply/2` priced: its
  lines, each with its share (`spend_discount`), and `%{spend_discount,
  promotion_id, promotion_name}` for the sale. The rule itself:
  `Zahlungs.Promotions.Spend`.
  """
  defdelegate spend(lines, promotions), to: Spend

  @doc """
  The next minimum-spend promotion within reach of a cart, or nil:
  `%{promotion_id, offer, missing, consignment?}`. Pure, like `spend/2`.
  """
  defdelegate spend_reminder(lines, promotions), to: Spend

  @doc """
  What the "buy X, get Y free" promotions among `promotions` offer on `product`,
  each text once: `["Beli 2 gratis 1"]`.
  """
  def offers(product, promotions) do
    for(%{kind: "buy_get"} = p <- promotions, Rule.matches?(p, product), do: Promotion.offer(p))
    |> Enum.uniq()
  end

  @doc """
  What each promotion took off in a range of local dates, from completed
  sales of the scope's store (every store of the organization for "all
  stores"), largest first: `[%{promotion_id, name, items, discount,
  revenue}]` (`revenue` is after the discount). A minimum-spend one counts all
  that its notes had but consignment goods, so an item may count for two.
  """
  def report(%Zahlungs.Scope{} = scope, %Date{} = from, %Date{} = to) do
    {start, finish} = LocalTime.day_range(from, to, scope.store)

    store_ids =
      case Zahlungs.Scope.store_id(scope) do
        nil -> Zahlungs.Stores.store_ids()
        store_id -> [store_id]
      end

    sold =
      from i in Zahlungs.Sales.SaleItem,
        join: s in assoc(i, :sale),
        as: :sale,
        where:
          s.store_id in ^store_ids and s.status == "completed" and s.inserted_at >= ^start and
            s.inserted_at <= ^finish,
        select: %{items: type(sum(i.quantity), :integer), revenue: sum(i.line_total)}

    per_line =
      from i in sold,
        where: not is_nil(i.promotion_name),
        group_by: [i.promotion_id, i.promotion_name],
        select_merge: %{
          promotion_id: i.promotion_id,
          name: i.promotion_name,
          discount: sum(i.discount)
        }

    per_note =
      from [i, sale: s] in sold,
        where: not is_nil(s.promotion_name) and not i.consignment,
        group_by: [s.promotion_id, s.promotion_name],
        select_merge: %{
          promotion_id: s.promotion_id,
          name: s.promotion_name,
          discount: sum(i.spend_discount)
        }

    Enum.sort_by(Repo.all(per_line) ++ Repo.all(per_note), & &1.discount, {:desc, Decimal})
  end

  @doc "The most a cashier may take off a sale by hand, in percent, or nil for no limit."
  def cashier_discount_limit(organization_id) do
    Repo.one(
      from o in Organization,
        where: o.id == ^organization_id,
        select: o.max_cashier_discount_percent
    )
  end

  @doc "Sets (or, blank, removes) the limit on a cashier's manual discount. Admins only."
  def set_cashier_discount_limit(%User{role: "admin"} = user, value) do
    value = if is_binary(value) and String.trim(value) == "", do: nil, else: value

    Organization
    |> Repo.get!(user.organization_id)
    |> Organization.discount_limit_changeset(%{max_cashier_discount_percent: value})
    |> Repo.update()
  end

  def set_cashier_discount_limit(_user, _value), do: {:error, :unauthorized}
end
