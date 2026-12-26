defmodule Zahlungs.Services.ProductLinks do
  @moduledoc """
  Ties the service products organizations once typed themselves to the platform
  operator's (`Zahlungs.CentralServices`), by their provider code.

  A typed product belongs to the operator's active product of the same code
  (spaces around it and case aside) when both are bills or neither is: a bill's
  margin is kept in another field, so it would sell with a fee of Rp 0. An
  inactive one waits: linking it would take the product off sale. Of several in
  one organization a single row is kept: the one linked already, else one on
  sale, else the last sold, else the newest. It gets its link and nothing else
  changes, so its services, margin and own old name, code and cost stay; the
  others are deleted, softly.

  This crosses organizations and checks nobody: it is for the migration, the
  release command that shows its outcome first, and the operator's own edits
  (`CentralServices`). What writes reads tables by named columns, not schemas,
  because the migration also runs on databases older than today's schemas.
  """
  import Ecto.Query

  alias Zahlungs.CentralServices.Product, as: Central
  alias Zahlungs.Repo
  alias Zahlungs.Services
  alias Zahlungs.Services.{CentralCatalog, Product}

  # When no person ever deleted a product: how the way back knows ours.
  @dropped_at ~N[2000-01-01 00:00:00]

  @doc "Links every typed product that has a twin: `{:ok, %{linked: n, dropped: n}}`."
  def link_all, do: Repo.retry_transaction(fn -> offered() |> plan() |> save() end)

  @doc """
  Links the typed products of this one operator's product, inside the caller's
  transaction: `%{linked: n, dropped: n}`, none while it is inactive.
  """
  def link(%Central{active: false}), do: save([])
  def link(%Central{} = central), do: [central] |> plan() |> save()

  @doc """
  Unlinks what was linked and brings back what was deleted for it:
  `{:ok, %{unlinked: n, restored: n}}`. A product priced from the operator's
  list has no code of its own and stays linked.
  """
  def unlink_all do
    Repo.retry_transaction(fn ->
      linked =
        from p in "service_products",
          where: not is_nil(p.central_product_id) and not is_nil(p.provider_code)

      dropped = from p in "service_products", where: p.deleted_at == ^@dropped_at

      %{
        unlinked: change(linked, central_product_id: nil),
        restored: change(dropped, deleted_at: nil)
      }
    end)
  end

  # By id: an update that searches the table would lock all of it.
  defp change(query, changes) do
    ids = Repo.all(select(query, [p], p.id))
    {count, _} = Repo.update_all(from(p in "service_products", where: p.id in ^ids), set: changes)
    count
  end

  @doc "A provider code as the database compares it: spaces around it and case aside."
  def code_key(code), do: (code || "") |> String.trim() |> String.downcase()

  ## What belongs together

  defp offered do
    Repo.all(
      from c in "central_service_products",
        where: c.active,
        select: map(c, [:id, :provider_code, :category])
    )
  end

  defp typed_query do
    from p in "service_products", where: is_nil(p.central_product_id) and is_nil(p.deleted_at)
  end

  # Per organization and operator's product, the ids of the typed product to
  # link (nil when the organization has a link already) and of those to drop.
  defp plan(offered) do
    offered = Map.new(offered, &{key(&1), &1.id})

    twins =
      from(p in typed_query(),
        where: not is_nil(p.provider_code),
        select: %{
          id: p.id,
          organization_id: p.organization_id,
          provider_code: p.provider_code,
          category: p.category,
          active: type(p.active, :boolean)
        }
      )
      |> Repo.all()
      |> Enum.filter(&is_map_key(offered, key(&1)))
      |> Enum.group_by(&{&1.organization_id, offered[key(&1)]})

    linked = linked_pairs()
    sold = last_sold(for {_pair, [_, _ | _] = same} <- twins, product <- same, do: product.id)

    for {{_organization_id, central_id} = pair, same} <- twins do
      ids =
        same |> Enum.sort_by(&{&1.active, sold[&1.id] || 0, &1.id}, :desc) |> Enum.map(& &1.id)

      {kept, dropped} = if pair in linked, do: {nil, ids}, else: {hd(ids), tl(ids)}
      %{central_id: central_id, kept: kept, dropped: dropped}
    end
  end

  defp key(product), do: {code_key(product.provider_code), product.category == "tagihan"}

  defp linked_pairs do
    from(p in "service_products",
      where: not is_nil(p.central_product_id),
      select: {p.organization_id, p.central_product_id}
    )
    |> Repo.all()
    |> MapSet.new()
  end

  defp last_sold([]), do: %{}

  defp last_sold(ids) do
    from(t in "service_transactions",
      where: t.service_product_id in ^ids,
      group_by: t.service_product_id,
      select: {t.service_product_id, max(t.id)}
    )
    |> Repo.all()
    |> Map.new()
  end

  defp save(plan) do
    linked =
      for %{kept: id, central_id: central_id} when id != nil <- plan do
        Repo.update_all(from(p in typed_query(), where: p.id == ^id),
          set: [central_product_id: central_id]
        )
      end

    dropped = Enum.flat_map(plan, & &1.dropped)

    if dropped != [],
      do:
        Repo.update_all(from(p in typed_query(), where: p.id in ^dropped),
          set: [deleted_at: @dropped_at]
        )

    %{linked: length(linked), dropped: length(dropped)}
  end

  ## Before it happens

  @doc """
  What `link_all/0` would do, changing nothing: per organization with typed
  products, by name, `%{organization, linked, prices, categories, checks,
  blocked, dropped, left}`. `prices` are the products whose price changes (`from`
  nil: not sold now, as the organization is on central services), `checks` those
  the cashier screen asks something else for, `blocked` those the provider can't
  deliver now by the operator's list, `dropped` the doubles with the price of the
  one that stays (`to` `:off`: it isn't on sale), `left` how many have no twin.
  """
  def preview do
    centrals = Map.new(Repo.all(from c in Central, where: c.active), &{&1.id, &1})
    plan = centrals |> Map.values() |> plan()

    typed =
      from(p in Product, where: is_nil(p.central_product_id) and is_nil(p.deleted_at))
      |> order_by([p], [p.name, p.id])
      |> Repo.all(skip_org_id: true)
      |> Enum.group_by(& &1.organization_id)

    organizations =
      Repo.all(
        from o in "organizations",
          order_by: [o.name, o.id],
          select: %{id: o.id, name: o.name, source: o.service_source}
      )

    kept = for %{kept: id} = twin when id != nil <- plan, into: %{}, do: {id, twin.central_id}
    dropped = for %{dropped: ids} = twin <- plan, id <- ids, into: %{}, do: {id, twin.central_id}
    links = links()

    for %{id: id} = organization <- organizations, products = typed[id] do
      pairs = for p <- products, central_id = kept[p.id], do: {p, centrals[central_id]}
      stays = Map.new(pairs, fn {p, c} -> {c.id, p} end)

      doubles =
        for p <- products, central_id = dropped[p.id] do
          {p, stays[central_id] || links[{id, central_id}], centrals[central_id]}
        end

      told(organization, products, pairs, doubles)
    end
  end

  # The products linked already, by organization and operator's product.
  defp links do
    from(p in Product, where: not is_nil(p.central_product_id))
    |> Repo.all(skip_org_id: true)
    |> Map.new(&{{&1.organization_id, &1.central_product_id}, &1})
  end

  defp told(organization, products, pairs, dropped) do
    %{
      organization: organization.name,
      linked: length(pairs),
      prices: Enum.flat_map(pairs, &price_change(&1, organization.source)),
      categories:
        for(
          {p, c} <- pairs,
          p.category != c.category,
          do: named(p, from: p.category, to: c.category)
        ),
      checks:
        for(
          {p, c} <- pairs,
          {p.owner_check, p.ask_months} != {c.owner_check, c.ask_months},
          do: named(p)
        ),
      blocked: for({p, c} <- pairs, blocked?(c) and not blocked?(p), do: named(p)),
      dropped:
        for(
          {p, stays, c} <- dropped,
          do: named(p, from: price(p), to: price_after(stays, c, organization.source))
        ),
      left: length(products) - length(pairs) - length(dropped)
    }
  end

  defp named(product, more \\ []),
    do: Map.merge(%{name: product.name, code: product.provider_code}, Map.new(more))

  defp price_change({product, central}, "central") do
    if product.active,
      do: [named(product, from: nil, to: price(CentralCatalog.fill(product, central, "central")))],
      else: []
  end

  defp price_change({product, central}, own) do
    {from, to} = {price(product), price(CentralCatalog.fill(product, central, own))}
    if from == nil or Decimal.equal?(from, to), do: [], else: [named(product, from: from, to: to)]
  end

  defp price_after(%{active: false}, _central, _source), do: :off
  defp price_after(stays, central, source), do: price(CentralCatalog.fill(stays, central, source))

  # A bill has no price of its own.
  defp price(product) do
    case Services.price_for(product, nil) do
      {:ok, %{price: price}} -> price
      {:error, :bill_required} -> nil
    end
  end

  defp blocked?(product), do: product.provider_status not in [nil, "normal"]
end
