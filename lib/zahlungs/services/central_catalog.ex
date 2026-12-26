defmodule Zahlungs.Services.CentralCatalog do
  @moduledoc """
  What an organization on central services (`CentralServices.source/1`) sells:
  the platform operator's products at its own margin.

  The organization keeps one row per product it priced, a `Services.Product`
  with `central_product_id`: only its margin, its rounding and whether it is
  sold. Name, codes and cost are read from the operator's product each time
  (`fill/2`), so a dearer harga usaha is a dearer selling price, by itself.
  For the organization, the cost is harga usaha: the operator's own cost and
  margin never leave this module.
  """
  import Ecto.Query

  alias Zahlungs.{Accounts, CentralServices, Repo}
  alias Zahlungs.Accounts.User
  alias Zahlungs.CentralServices.Product, as: Central
  alias Zahlungs.Services.{Pricing, Product}

  ## Reading

  @doc """
  The products the current organization priced and the operator still offers,
  filled, by name; options as `Services.list_products/1`.
  """
  def list_products(opts \\ []) do
    opts
    |> products_query()
    |> order_by([_p, c], [c.name, c.id])
    |> page(opts[:limit], opts[:offset])
    |> select([p, c], {p, c})
    |> Repo.all()
    |> Enum.map(fn {link, central} -> fill(link, central) end)
  end

  def count_products(opts \\ []), do: opts |> products_query() |> Repo.aggregate(:count)

  @doc "The product with this id, filled, when it is sold now; else nil."
  def get_sellable(id) do
    [active: true]
    |> products_query()
    |> where([p], p.id == ^id)
    |> select([p, c], {p, c})
    |> Repo.one()
    |> case do
      {link, central} -> fill(link, central)
      nil -> nil
    end
  end

  defp products_query(opts) do
    from(p in Product,
      join: c in Central,
      on: c.id == p.central_product_id,
      where: c.active
    )
    |> selling(opts[:active])
    |> in_category(opts[:category])
    |> of_operator(opts[:operator])
  end

  defp selling(query, nil), do: query
  defp selling(query, active), do: where(query, [p], p.active == ^active)

  defp in_category(query, category) when category in [nil, ""], do: query
  defp in_category(query, category), do: where(query, [_p, c], c.category == ^category)

  defp of_operator(query, operator) when operator in [nil, ""], do: query

  defp of_operator(query, "other"),
    do: where(query, [_p, c], is_nil(c.operator) and c.category in ["pulsa", "paket_data"])

  defp of_operator(query, operator), do: where(query, [_p, c], c.operator == ^operator)

  defp page(query, nil, _offset), do: query
  defp page(query, limit, offset), do: query |> limit(^limit) |> offset(^(offset || 0))

  @copied ~w(name category operator provider_code provider_check_code owner_check ask_months
             provider_status)a

  # A bill's harga usaha follows the bill (`bill_price/3`), so it has no cost here.
  defp fill(%Product{} = link, %Central{} = central) do
    link
    |> Map.merge(Map.take(central, @copied))
    |> Map.put(:cost, CentralServices.business_price(central) || Decimal.new(0))
  end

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
  `{:ok, [%{central_id, name, category, operator, provider_code, business_price,
  product}]}`. `business_price` is nil for a bill; `product` is the organization's
  own row, filled, or nil when it isn't priced yet. Options: `:category`, `:search`.
  """
  def offers(%User{} = admin, opts \\ []) do
    with :ok <- check_admin(admin) do
      links = Repo.all(from p in Product, where: not is_nil(p.central_product_id))
      links = Map.new(links, &{&1.central_product_id, &1})

      {:ok,
       from(c in Central, where: c.active, order_by: [c.name, c.id])
       |> offered_in(opts[:category])
       |> matching(String.trim(opts[:search] || ""))
       |> Repo.all()
       |> Enum.map(&offer(&1, links[&1.id]))}
    end
  end

  defp offered_in(query, category) when category in [nil, ""], do: query
  defp offered_in(query, category), do: where(query, [c], c.category == ^category)

  defp matching(query, ""), do: query

  # The text is literal: % and _ too.
  defp matching(query, text) do
    pattern = "%" <> String.replace(text, ~r/[\\%_]/, "\\\\\\0") <> "%"
    where(query, [c], like(c.name, ^pattern) or like(c.provider_code, ^pattern))
  end

  defp offer(central, link) do
    central
    |> Map.take(~w(name category operator provider_code)a)
    |> Map.merge(%{
      central_id: central.id,
      business_price: CentralServices.business_price(central),
      product: link && fill(link, central)
    })
  end

  ## The organization's margins

  @doc """
  Sets the same margin on the operator's products `central_ids`, all or none:
  `"margin_type"`, `"margin_value"`, `"price_rounding"` and, for bills, `"bill_fee"`
  per month. A product priced for the first time is on sale; one taken off
  sale stays off. `{:ok, count}` or `{:error, reason}`: `:not_admin`,
  `:not_central`, `:none_chosen`, `:unavailable` (the operator no longer offers one
  of them), or the changeset of the product that was refused (a bill's fee is
  its `:api_extra_fee`).
  """
  def set_margins(%User{} = admin, central_ids, attrs) do
    ids = Enum.uniq(central_ids)

    with :ok <- check_admin(admin),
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
  `{:error, :not_admin | :not_central | :unavailable}` (it has no margin yet).
  """
  def set_selling(%User{} = admin, central_id, selling?) when is_boolean(selling?) do
    with :ok <- check_admin(admin) do
      link = Repo.one(from p in Product, where: p.central_product_id == ^central_id)

      if link do
        link |> Ecto.Changeset.change(active: selling?) |> Repo.update!()
        :ok
      else
        {:error, :unavailable}
      end
    end
  end

  # Enters the admin's organization, as the database has it.
  defp check_admin(%User{id: id}) do
    user = Accounts.get_user!(id)

    cond do
      not Accounts.admin?(user) ->
        {:error, :not_admin}

      CentralServices.source(user.organization_id) != "central" ->
        {:error, :not_central}

      true ->
        Repo.put_org_id(user.organization_id)
        :ok
    end
  end
end
