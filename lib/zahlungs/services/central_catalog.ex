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

  On central services a product the admin hasn't set sells too, at the operator's
  default margin (`CentralServices.default_margin/0`), unless there is none. It
  has no row until it is needed (`keep/1`: the first sale or check, or when it is
  taken off sale); until then its id is a text, `"pusat-"` and the id of the
  operator's product. `default_margin` says that a row follows that margin; on own
  accounts such a row counts as not set.

  A product the organization once typed itself and the operator doesn't have is
  "unlinked": it keeps selling on an own account as it is, until
  `Zahlungs.Services.ProductLinks` finds its twin.
  """
  import Ecto.Query

  alias Zahlungs.{Accounts, CentralServices, Deposits, Repo}
  alias Zahlungs.Accounts.User
  alias Zahlungs.CentralServices.Product, as: Central
  alias Zahlungs.Services.{Pricing, Product}

  @max_id 9_223_372_036_854_775_807

  ## Reading

  @doc """
  The products the operator offers and the current organization has a margin for,
  its own or on central services the default one, filled for `source`, by name;
  none for one on its own accounts without an active one. Options: `:category`,
  `:active`.
  """
  def list_products(source, opts \\ []) do
    if cost_known?(source) do
      default = default_margin(source)
      links = links()

      for central <- offered(opts),
          link = priced(links[central.id], central, default),
          opts[:active] in [nil, link.active],
          do: fill(link, central, source)
    else
      []
    end
  end

  # May the organization know what the products cost? On its own accounts that
  # is the operator's own cost: only once it has such an account. One that never
  # had could later work out the operator's margin from its harga usaha.
  defp cost_known?("central"), do: true
  defp cost_known?(_own), do: Deposits.list_active_accounts() != []

  @doc """
  The product with this id (a row's, or the text of one without a row), filled
  for `source`, when it is sold now; else nil.
  """
  def get_sellable(id, source) do
    with {link, central_id} <- find_link(id),
         %Central{active: true} = central <- Repo.get(Central, central_id),
         %Product{active: true} = link <- priced(link, central, default_margin(source)) do
      fill(link, central, source)
    else
      _ -> nil
    end
  end

  # The text id still names the product once it has a row.
  defp find_link("pusat-" <> central_id) do
    case Integer.parse(central_id) do
      {central_id, ""} when central_id in 1..@max_id -> {link_to(central_id), central_id}
      _ -> nil
    end
  end

  defp find_link(id) do
    with %Product{central_product_id: central_id} = link when central_id != nil <-
           Repo.one(from p in Product, where: p.id == ^id and is_nil(p.deleted_at)),
         do: {link, central_id}
  end

  defp link_to(central_id),
    do: Repo.one(from p in Product, where: p.central_product_id == ^central_id)

  # Every row the organization has for the operator's products, by theirs.
  defp links do
    from(p in Product, where: not is_nil(p.central_product_id) and is_nil(p.deleted_at))
    |> Repo.all()
    |> Map.new(&{&1.central_product_id, &1})
  end

  # The operator's products on offer, by name.
  defp offered(opts) do
    from(c in Central, where: c.active, order_by: [c.name, c.id])
    |> narrowed(opts)
    |> Repo.all()
  end

  # nil on own accounts, whatever the operator set.
  defp default_margin("central"), do: CentralServices.default_margin()
  defp default_margin(_own), do: nil

  # The row (or nil) with the margin it sells at now; nil when it has none.
  defp priced(%Product{default_margin: false} = link, _central, _default), do: link
  defp priced(_link, _central, nil), do: nil

  defp priced(link, central, default) do
    link = link || %Product{id: "pusat-#{central.id}", central_product_id: central.id}

    %{
      link
      | default_margin: true,
        margin_type: "amount",
        margin_value: default,
        api_extra_fee: default,
        price_rounding: 0
    }
  end

  @doc """
  The product with a row of its own, for what must point at one: made here when
  it has none. Of two at once one makes it; the other finds it, or runs its
  transaction again (`Repo.retry_transaction/1`).
  """
  def keep(%Product{id: id} = product) when is_integer(id), do: product

  def keep(%Product{central_product_id: central_id} = product) do
    Repo.insert!(
      %Product{
        name: product.name,
        category: product.category,
        central_product_id: central_id,
        organization_id: Repo.get_org_id(),
        default_margin: true,
        # Not read while the row follows the default, only by a release from
        # before it: that one must not sell at no margin.
        margin_value: product.margin_value,
        api_extra_fee: product.api_extra_fee
      },
      on_conflict: :nothing,
      conflict_target: []
    )

    id =
      Repo.one!(
        from p in Product,
          where: p.central_product_id == ^central_id,
          select: p.id,
          lock: "LOCK IN SHARE MODE"
      )

    %{product | id: id}
  end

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
  row, filled, or nil when it has no margin; with `default_margin` it is at the
  operator's. Options: `:category`, `:search`.
  `{:error, :not_admin | :no_deposit_account}`: the latter for one on its own
  accounts without an active one.
  """
  def offers(%User{} = admin, opts \\ []) do
    with {:ok, source} <- enter(admin),
         :ok <- if(cost_known?(source), do: :ok, else: {:error, :no_deposit_account}) do
      {default, links} = {default_margin(source), links()}

      {:ok,
       for(
         central <- offered(opts),
         do: offer(central, priced(links[central.id], central, default), source)
       )}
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
      # A cashier's first sale may make one of these rows meanwhile.
      Repo.retry_transaction(fn -> save_margins(ids, attrs) end)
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
          {:replace,
           ~w(margin_type margin_value api_extra_fee price_rounding default_margin updated_at)a},
        conflict_target: []
      )

    with {:error, changeset} <- result, do: Repo.rollback(changeset)
  end

  defp margin_attrs(%Central{category: "tagihan"}, attrs),
    do: %{"api_extra_fee" => attrs["bill_fee"], "price_rounding" => attrs["price_rounding"]}

  defp margin_attrs(_central, attrs),
    do: Map.take(attrs, ~w(margin_type margin_value price_rounding))

  @doc """
  Lets the operator's products `central_ids` follow the default margin again,
  all or none; one taken off sale stays off. `{:ok, count}` or `{:error,
  :not_admin | :none_chosen | :unavailable}`: the last when the operator no longer
  offers one of them, or has no default margin for this organization.
  """
  def use_default(%User{} = admin, central_ids) do
    ids = Enum.uniq(central_ids)

    with {:ok, source} <- enter(admin),
         :ok <- if(ids == [], do: {:error, :none_chosen}, else: :ok),
         true <- default_margin(source) != nil and count_offered(ids) == length(ids) do
      now = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)

      Repo.update_all(from(p in Product, where: p.central_product_id in ^ids),
        set: [default_margin: true, updated_at: now]
      )

      {:ok, length(ids)}
    else
      false -> {:error, :unavailable}
      error -> error
    end
  end

  defp count_offered(ids),
    do: Repo.aggregate(from(c in Central, where: c.id in ^ids and c.active), :count)

  @doc """
  Puts a product that has a margin, its own or the default, on sale or takes it
  off, its margin kept: `:ok` or `{:error, :not_admin | :unavailable}`.
  """
  def set_selling(%User{} = admin, central_id, selling?) when is_boolean(selling?) do
    with {:ok, source} <- enter(admin),
         %Central{} = central <- Repo.get(Central, central_id),
         %Product{} = link <- priced(link_to(central.id), central, default_margin(source)) do
      {:ok, _} =
        Repo.retry_transaction(fn -> save_selling(fill(link, central, source), selling?) end)

      :ok
    else
      nil -> {:error, :unavailable}
      error -> error
    end
  end

  defp save_selling(link, selling?) do
    %{id: id} = keep(link)
    now = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)

    Repo.update_all(from(p in Product, where: p.id == ^id),
      set: [active: selling?, updated_at: now]
    )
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
