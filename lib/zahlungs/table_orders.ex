defmodule Zahlungs.TableOrders do
  @moduledoc """
  Orders customers send from a table's QR code in a coffee shop (spec
  `docs/superpowers/specs/2026-12-16-pesan-meja-design.md`). Everything comes
  from the token: the table, its store and organization; the customer only
  gives a name and quantities. Changes are broadcast on
  `"table_orders:store:<id>"`.
  """
  import Ecto.Query

  alias Zahlungs.Catalog.Product
  alias Zahlungs.{Catalog, LocalTime, Promotions, Repo, Scope, Tables}
  alias Zahlungs.Shifts.Shift
  alias Zahlungs.TableOrders.{Item, Order}

  @max_lines 20
  @max_quantity 20
  @max_waiting 5
  @max_name 40
  @max_id 9_223_372_036_854_775_807

  @doc "Listens for changes to a store's table orders: `{:table_orders_changed, store_id}`."
  def subscribe(store_id), do: Phoenix.PubSub.subscribe(Zahlungs.PubSub, topic(store_id))

  defp broadcast(store_id) do
    Phoenix.PubSub.broadcast(Zahlungs.PubSub, topic(store_id), {:table_orders_changed, store_id})
  end

  defp topic(store_id), do: "table_orders:store:#{store_id}"

  @doc "Whether a cashier has a shift open in the store (else the shop is closed)."
  def open?(store_id) do
    Repo.exists?(from s in Shift, where: s.store_id == ^store_id and s.status == "open")
  end

  @doc """
  The store's active menu items for the order page, each with today's price
  after promotions (shown only; the sale prices it again).
  """
  def menu(store) do
    scope = Scope.for_store(store)

    products = Catalog.list_products(scope, kind: "menu", active: true)
    promotions = Promotions.active_for(store, LocalTime.today(store))

    products
    |> Enum.map(&%{product: &1, quantity: 1, unit_price: &1.price})
    |> Promotions.apply(promotions)
    |> Enum.map(&%{product: &1.product, price: Decimal.sub(&1.unit_price, &1.discount)})
  end

  @doc """
  Places an order for the table of `token`. `lines` maps product ids to
  quantities (text or integers); 0 or blank lines are left out.
  """
  def place(token, name, lines) do
    with {:ok, %{table: table, store: store}} <- Tables.get_by_token(token),
         :ok <- enter(store),
         :ok <- if(open?(store.id), do: :ok, else: {:error, :closed}),
         {:ok, name} <- check_name(name),
         {:ok, lines} <- parse_lines(lines),
         {:ok, products} <- menu_products(lines) do
      Repo.transaction(fn ->
        # Serializes orders of one table, so the waiting limit holds.
        Repo.one!(from t in Tables.Table, where: t.id == ^table.id, lock: "FOR UPDATE")

        if waiting(table.id) >= @max_waiting, do: Repo.rollback(:too_many_waiting)

        order =
          Repo.insert!(%Order{
            store_id: store.id,
            dining_table_id: table.id,
            table_number: table.number,
            customer_name: name,
            status: "new"
          })

        for {id, quantity} <- lines do
          Repo.insert!(%Item{
            table_order_id: order.id,
            product_id: id,
            name: Map.fetch!(products, id).name,
            quantity: quantity
          })
        end

        Repo.preload(order, items: from(i in Item, order_by: i.id))
      end)
      |> tap(fn
        {:ok, order} -> broadcast(order.store_id)
        _ -> :ok
      end)
    end
  end

  defp enter(store) do
    Repo.put_org_id(store.organization_id)
    :ok
  end

  defp waiting(table_id) do
    Repo.aggregate(
      from(o in Order, where: o.dining_table_id == ^table_id and o.status == "new"),
      :count
    )
  end

  defp check_name(name) when is_binary(name) do
    name = String.trim(name)

    if name != "" and String.length(name) <= @max_name,
      do: {:ok, name},
      else: {:error, :name_required}
  end

  defp check_name(_name), do: {:error, :name_required}

  defp parse_lines(lines) when is_map(lines) do
    lines
    |> Enum.reduce_while([], fn {id, quantity}, acc ->
      case quantity(quantity) do
        0 -> {:cont, acc}
        :invalid -> {:halt, {:error, :invalid_quantity}}
        q -> {:cont, [{product_id(id), q} | acc]}
      end
    end)
    |> case do
      {:error, _} = error -> error
      [] -> {:error, :empty}
      list when length(list) > @max_lines -> {:error, :too_many_lines}
      list -> {:ok, Enum.reverse(list)}
    end
  end

  defp parse_lines(_lines), do: {:error, :empty}

  defp quantity(nil), do: 0
  defp quantity(q) when is_integer(q) and q >= 0 and q <= @max_quantity, do: q
  defp quantity(q) when is_integer(q), do: :invalid

  defp quantity(text) when is_binary(text) do
    case String.trim(text) do
      "" ->
        0

      trimmed ->
        case Integer.parse(trimmed) do
          {q, ""} -> quantity(q)
          _ -> :invalid
        end
    end
  end

  defp quantity(_q), do: :invalid

  defp product_id(id) when is_integer(id) and id > 0 and id <= @max_id, do: id

  defp product_id(text) when is_binary(text) do
    case Integer.parse(text) do
      {id, ""} -> product_id(id)
      _ -> nil
    end
  end

  defp product_id(_id), do: nil

  # The organization's active menu products, by id; any other id is refused.
  defp menu_products(lines) do
    ids = Enum.map(lines, &elem(&1, 0))

    if Enum.any?(ids, &is_nil/1) or length(Enum.uniq(ids)) != length(ids) do
      {:error, :not_on_menu}
    else
      found =
        Repo.all(
          from p in Product,
            where: p.id in ^ids and p.kind == "menu" and p.active and is_nil(p.deleted_at)
        )

      if length(found) == length(ids),
        do: {:ok, Map.new(found, &{&1.id, &1})},
        else: {:error, :not_on_menu}
    end
  end
end
