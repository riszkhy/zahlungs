defmodule Zahlungs.Services.CentralCatalog do
  @moduledoc """
  What an organization sells: the platform operator's products
  (`Zahlungs.CentralServices`) at its own margin.

  The organization keeps one row per product it priced, a `Services.Product`
  with `central_product_id`: only its margin, its rounding and whether it is
  sold. Name, codes and cost are read from the operator's product each time
  (`fill/3`), so a dearer product is a dearer selling price, by itself.

  The cost depends on who pays the provider (`CentralServices.source/1`): on
  the organization's own deposit accounts it is what the provider charges; on
  central services it is harga usaha, and the operator's own cost and margin
  never leave this module. An organization with neither is shown nothing
  (`offers/2`, `list_products/2`): the provider's price isn't its own.

  A product the organization once typed itself and the operator doesn't have is
  "unlinked": it keeps selling on an own account as it is, until
  `Zahlungs.Services.ProductLinks` finds its twin.
  """
  import Ecto.Query

  alias Zahlungs.{Accounts, CentralServices, Deposits, Repo}
  alias Zahlungs.Accounts.User
  alias Zahlungs.CentralServices.Product, as: Central
  alias Zahlungs.Services.{Pricing, Product}

  ## Reading

  @doc """
  The products the current organization priced and the operator still offers,
  filled for `source`, by name; none for one on its own accounts
  without an active one. Options: `:category`, `:active`.
  """
  def list_products(source, opts \\ []) do
    if cost_known?(source) do
      opts
      |> products_query()
      |> order_by([_p, c], [c.name, c.id])
      |> select([p, c], {p, c})
      |> Repo.all()
      |> Enum.map(fn {link, central} -> fill(link, central, source) end)
    else
      []
    end
  end

  # May the organization know what the products cost? On its own accounts that
  # is the operator's own cost: only once it has such an account. One that never
  # had could later work out the operator's margin from its harga usaha.
  defp cost_known?("central"), do: true
  defp cost_known?(_own), do: Deposits.list_active_accounts() != []

  @doc "The product with this id, filled for `source`, when it is sold now; else nil."
  def get_sellable(id, source) do
    [active: true]
    |> products_query()
    |> where([p], p.id == ^id)
    |> select([p, c], {p, c})
    |> Repo.one()
    |> case do
      {link, central} -> fill(link, central, source)
      nil -> nil
    end
  end

  defp products_query(opts) do
    from(p in Product,
      join: c in Central,
      on: c.id == p.central_product_id,
      where: c.active and is_nil(p.deleted_at)
    )
    |> selling(opts[:active])
    |> in_category(opts[:category])
  end

  defp selling(query, nil), do: query
  defp selling(query, active), do: where(query, [p], p.active == ^active)

  defp in_category(query, category) when category in [nil, ""], do: query
  defp in_category(query, category), do: where(query, [_p, c], c.category == ^category)

  @copied ~w(name category operator provider_code provider_check_code owner_check ask_months
             provider_status)a

  @doc false
  # The organization's row with what the operator's product says.
  def fill(%Product{} = link, %Central{} = central, source) do
    cost = cost(central, source) || Decimal.new(0)

    link
    |> Map.merge(Map.take(central, @copied))
    |> Map.merge(%{cost: cost, provider_price: dearer_price(link, central, source)})
  end

  # On an own account a bill's cost is the note of the provider's admin fee per
  # month, for a bill entered by hand; its harga usaha follows the bill
  # (`bill_price/3`), so on central services it has none.
  defp cost(central, "central"), do: CentralServices.business_price(central)
  defp cost(central, _own), do: central.cost

  # What the provider last charged the organization, while that is above the
  # operator's cost and nothing changed there since: "Modal SBI naik".
  defp dearer_price(%Product{provider_price: %Decimal{} = price} = link, central, "own")
       when link.provider_checked_at != nil do
    if Decimal.gt?(price, central.cost) and
         NaiveDateTime.compare(link.provider_checked_at, central.updated_at) == :gt,
       do: price
  end

  defp dearer_price(_link, _central, _source), do: nil

  @doc "What the operator pays the provider for the product; for the transaction, never to show."
  def provider_cost(%Product{central_product_id: id}),
    do: Repo.one!(from c in Central, where: c.id == ^id, select: c.cost)

  @doc """
  What a bill costs the customer and the organization, from the provider's
  total and the months: harga usaha, and on it the organization's fee per
  month, rounded up.
  """
  def bill_price(%Product{central_product_id: id} = product, provider_total, months) do
    cost = Central |> Repo.get!(id) |> CentralServices.business_bill_price(provider_total, months)
    price = product.api_extra_fee |> Decimal.mult(months) |> Decimal.add(cost)
    %{price: Pricing.round_up(price, product.price_rounding), cost: cost}
  end

  @doc """
  Every product the operator offers, by name, for an admin to price:
  `{:ok, [%{central_id, name, category, operator, provider_code, cost, product}]}`.
  `cost` is the organization's (see above), nil for a bill; `product` is its own
  row, filled, or nil when it isn't priced yet. Options: `:category`, `:search`.
  `{:error, :not_admin | :no_deposit_account}`: the latter for one on its own
  accounts without an active one.
  """
  def offers(%User{} = admin, opts \\ []) do
    with {:ok, source} <- enter(admin),
         :ok <- if(cost_known?(source), do: :ok, else: {:error, :no_deposit_account}) do
      links = Repo.all(from p in Product, where: not is_nil(p.central_product_id))
      links = Map.new(links, &{&1.central_product_id, &1})

      {:ok,
       from(c in Central, where: c.active, order_by: [c.name, c.id])
       |> narrowed(opts)
       |> Repo.all()
       |> Enum.map(&offer(&1, links[&1.id], source))}
    end
  end

  # Both an operator's product and an organization's have these fields.
  defp narrowed(query, opts),
    do: query |> offered_in(opts[:category]) |> matching(String.trim(opts[:search] || ""))

  defp offered_in(query, category) when category in [nil, ""], do: query
  defp offered_in(query, category), do: where(query, [c], c.category == ^category)

  defp matching(query, ""), do: query

  # The text is literal: % and _ too.
  defp matching(query, text) do
    pattern = "%" <> String.replace(text, ~r/[\\%_]/, "\\\\\\0") <> "%"
    where(query, [c], like(c.name, ^pattern) or like(c.provider_code, ^pattern))
  end

  defp offer(central, link, source) do
    central
    |> Map.take(~w(name category operator provider_code)a)
    |> Map.merge(%{
      central_id: central.id,
      cost: if(central.category != "tagihan", do: cost(central, source)),
      product: link && fill(link, central, source)
    })
  end

  @doc """
  The products the organization once typed itself and the operator doesn't have,
  by name, for its admin: `{:ok, products}`, none on central services. Options as
  `offers/2`.
  """
  def unlinked(%User{} = admin, opts \\ []) do
    with {:ok, source} <- enter(admin) do
      if source == "central",
        do: {:ok, []},
        else:
          {:ok,
           unlinked_query()
           |> order_by([p], [p.name, p.id])
           |> narrowed(opts)
           |> Repo.all()}
    end
  end

  defp unlinked_query,
    do: from(p in Product, where: is_nil(p.central_product_id) and is_nil(p.deleted_at))

  ## The organization's margins

  @doc """
  Sets the same margin on the operator's products `central_ids`, all or none:
  `"margin_type"`, `"margin_value"`, `"price_rounding"` and, for bills, `"bill_fee"`
  per month. A product priced for the first time is on sale; one taken off
  sale stays off. `{:ok, count}` or `{:error, reason}`: `:not_admin`,
  `:none_chosen`, `:unavailable` (the operator no longer offers one of them), or
  the changeset of the product that was refused (a bill's fee is its
  `:api_extra_fee`).
  """
  def set_margins(%User{} = admin, central_ids, attrs) do
    ids = Enum.uniq(central_ids)

    with {:ok, _source} <- enter(admin),
         :ok <- if(ids == [], do: {:error, :none_chosen}, else: :ok) do
      Repo.transaction(fn -> save_margins(ids, attrs) end)
    end
  end

  defp save_margins(ids, attrs) do
    offered = Repo.all(from c in Central, where: c.id in ^ids and c.active, order_by: c.id)
    if length(offered) != length(ids), do: Repo.rollback(:unavailable)
    Enum.each(offered, &save_margin(&1, attrs))
    length(offered)
  end

  defp save_margin(central, attrs) do
    result =
      %Product{name: central.name, category: central.category, central_product_id: central.id}
      |> Product.margin_changeset(margin_attrs(central, attrs))
      |> Repo.insert(
        on_conflict:
          {:replace, ~w(margin_type margin_value api_extra_fee price_rounding updated_at)a},
        conflict_target: []
      )

    with {:error, changeset} <- result, do: Repo.rollback(changeset)
  end

  defp margin_attrs(%Central{category: "tagihan"}, attrs),
    do: %{"api_extra_fee" => attrs["bill_fee"], "price_rounding" => attrs["price_rounding"]}

  defp margin_attrs(_central, attrs),
    do: Map.take(attrs, ~w(margin_type margin_value price_rounding))

  @doc """
  Puts a priced product on sale or takes it off, its margin kept: `:ok` or
  `{:error, :not_admin | :unavailable}` (it has no margin yet).
  """
  def set_selling(%User{} = admin, central_id, selling?) when is_boolean(selling?) do
    with {:ok, _source} <- enter(admin) do
      link = Repo.one(from p in Product, where: p.central_product_id == ^central_id)

      if link do
        link |> Ecto.Changeset.change(active: selling?) |> Repo.update!()
        :ok
      else
        {:error, :unavailable}
      end
    end
  end

  @doc """
  Puts one of `unlinked/2` on sale or takes it off: `:ok` or
  `{:error, :not_admin | :unavailable}`.
  """
  def set_unlinked_selling(%User{} = admin, id, selling?) when is_boolean(selling?),
    do: change_unlinked(admin, id, active: selling?)

  @doc """
  Deletes one of `unlinked/2`, softly: the services that name it keep it. Answers
  as `set_unlinked_selling/3`.
  """
  def delete_unlinked(%User{} = admin, id) do
    now = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)
    change_unlinked(admin, id, deleted_at: now)
  end

  # One statement: the operator may link the product at this very moment.
  defp change_unlinked(admin, id, changes) do
    with {:ok, _source} <- enter(admin) do
      now = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)
      query = where(unlinked_query(), [p], p.id == ^id)

      case Repo.update_all(query, set: [updated_at: now] ++ changes) do
        {0, _} -> {:error, :unavailable}
        {1, _} -> :ok
      end
    end
  end

  # Enters the admin's organization, as the database has it: `{:ok, source}`.
  defp enter(%User{id: id}) do
    user = Accounts.get_user!(id)

    if Accounts.admin?(user) do
      Repo.put_org_id(user.organization_id)
      {:ok, CentralServices.source(user.organization_id)}
    else
      {:error, :not_admin}
    end
  end
end
