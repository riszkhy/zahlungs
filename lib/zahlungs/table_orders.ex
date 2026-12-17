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
  alias Zahlungs.{Catalog, LocalTime, Promotions, Repo, Scope, Shifts, Tables}
  alias Zahlungs.Shifts.Shift
  alias Zahlungs.Stores.Store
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
         {:ok, name} <- check_name(name),
         {:ok, lines} <- parse_lines(lines),
         {:ok, products} <- menu_products(lines) do
      fn -> insert_order(table, store, name, lines, products) end
      |> Repo.transaction()
      |> tap(&broadcast_ok/1)
    end
  end

  defp insert_order(table, store, name, lines, products) do
    # Shared lock on the store first: a closing till (which locks it for
    # update) either sees this order and cancels it, or this sees it closed.
    Repo.one!(from s in Store, where: s.id == ^store.id, lock: "LOCK IN SHARE MODE")
    if not open?(store.id), do: Repo.rollback(:closed)

    # Serializes orders of one table, so the waiting limit holds.
    Repo.one!(from t in Tables.Table, where: t.id == ^table.id, lock: "FOR UPDATE")

    if waiting_at_table(table.id) >= @max_waiting, do: Repo.rollback(:too_many_waiting)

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
  end

  defp enter(store) do
    Repo.put_org_id(store.organization_id)
    :ok
  end

  defp waiting_at_table(table_id) do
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

  ## At the till

  @doc """
  The orders waiting for a cashier (`new`) in the scope's store, or in every
  store of the organization when it has none: how many, and how long the
  oldest has waited at `now` (UTC), in seconds (`nil` when none wait).
  """
  def waiting(%Scope{} = scope, now \\ NaiveDateTime.utc_now()) do
    query =
      case Scope.store_id(scope) do
        nil -> from o in Order, where: o.store_id in ^Zahlungs.Stores.store_ids()
        store_id -> from o in Order, where: o.store_id == ^store_id
      end

    {count, oldest} =
      Repo.one(
        from o in query, where: o.status == "new", select: {count(o.id), min(o.inserted_at)}
      )

    %{count: count, oldest_seconds: oldest && max(NaiveDateTime.diff(now, oldest), 0)}
  end

  @doc """
  The orders a cashier sees: `new` ones of their open shift's store and those
  they took themselves, oldest first, with items. None without an open shift.
  """
  def list_open(user) do
    case Shifts.current_shift(user) do
      nil ->
        []

      shift ->
        Repo.all(
          from o in Order,
            where:
              o.store_id == ^shift.store_id and
                (o.status == "new" or (o.status == "taken" and o.taken_by_id == ^user.id)),
            order_by: [asc: o.inserted_at, asc: o.id],
            preload: [items: ^from(i in Item, order_by: i.id)]
        )
    end
  end

  @doc """
  Takes an order into the cashier's cart: a `new` one of their store (or one
  they took already) becomes `taken` by them and their shift. Locked, so two
  cashiers can't both take it.
  """
  def take(user, id) do
    with %Shift{} = shift <- Shifts.current_shift(user) || {:error, :no_open_shift} do
      fn -> take_locked(id, user, shift) end
      |> Repo.transaction()
      |> tap(&broadcast_ok/1)
    end
  end

  defp take_locked(id, user, shift) do
    case lock_order(id, shift.store_id) do
      %Order{status: "new"} = order ->
        mark_taken(order, user, shift)

      %Order{status: "taken", taken_by_id: by} = order when by == user.id ->
        mark_taken(order, user, shift)

      _ ->
        Repo.rollback(:not_available)
    end
  end

  defp mark_taken(order, user, shift) do
    order
    |> Ecto.Changeset.change(status: "taken", taken_by_id: user.id, taken_shift_id: shift.id)
    |> Repo.update!()
    |> Repo.preload(items: from(i in Item, order_by: i.id))
  end

  @doc "Puts an order the cashier took back in the queue."
  def release(user, id) do
    with {:ok, id} <- order_id(id),
         %Order{store_id: store_id} <-
           Repo.get_by(Order, id: id, status: "taken", taken_by_id: user.id) do
      Repo.update_all(
        from(o in Order,
          where: o.id == ^id and o.status == "taken" and o.taken_by_id == ^user.id
        ),
        set: [status: "new", taken_by_id: nil, taken_shift_id: nil, updated_at: now()]
      )

      broadcast(store_id)
    end

    :ok
  end

  @doc "Refuses a `new` order of the cashier's store (a joke, the wrong table)."
  def reject(user, id) do
    with %Shift{} = shift <- Shifts.current_shift(user) || {:error, :not_available},
         {:ok, id} <- order_id(id) do
      case Repo.update_all(
             from(o in Order,
               where: o.id == ^id and o.store_id == ^shift.store_id and o.status == "new"
             ),
             set: [status: "rejected", updated_at: now()]
           ) do
        {1, _} ->
          broadcast(shift.store_id)
          :ok

        _ ->
          {:error, :not_available}
      end
    else
      _ -> {:error, :not_available}
    end
  end

  @doc """
  Inside a sale's transaction: the order being paid, locked, which must be
  `taken` by this cashier. No id: `{:ok, nil}`.
  """
  def lock_for_sale(_user, id) when id in [nil, ""], do: {:ok, nil}

  def lock_for_sale(user, id) do
    with {:ok, id} <- order_id(id),
         %Order{status: "taken", taken_by_id: by} = order when by == user.id <-
           Repo.one(from o in Order, where: o.id == ^id, lock: "FOR UPDATE") do
      {:ok, order}
    else
      _ -> {:error, :table_order_unavailable}
    end
  end

  @doc "Inside the sale's transaction: the order is paid by `sale`."
  def mark_paid(nil, _sale), do: {:ok, nil}

  def mark_paid(%Order{} = order, sale) do
    order |> Ecto.Changeset.change(status: "paid", sale_id: sale.id) |> Repo.update()
  end

  @doc """
  Inside `Shifts.close_shift/3`, after the shift is closed: its taken orders go
  back to the queue; with no shift left open in the store, the queue is
  cancelled ("kasir tutup").
  """
  def after_shift_closed(%Shift{} = shift) do
    Repo.update_all(
      from(o in Order, where: o.taken_shift_id == ^shift.id and o.status == "taken"),
      set: [status: "new", taken_by_id: nil, taken_shift_id: nil, updated_at: now()]
    )

    unless open?(shift.store_id) do
      Repo.update_all(
        from(o in Order, where: o.store_id == ^shift.store_id and o.status == "new"),
        set: [status: "cancelled", cancel_reason: "kasir tutup", updated_at: now()]
      )
    end

    :ok
  end

  @doc "Tells the store's screens its table orders changed."
  def changed(store_id), do: broadcast(store_id)

  defp broadcast_ok({:ok, %Order{store_id: store_id}}), do: broadcast(store_id)
  defp broadcast_ok(_result), do: :ok

  defp lock_order(id, store_id) do
    case order_id(id) do
      {:ok, id} ->
        Repo.one(
          from o in Order, where: o.id == ^id and o.store_id == ^store_id, lock: "FOR UPDATE"
        )

      _ ->
        nil
    end
  end

  defp order_id(id) do
    case product_id(id) do
      nil -> {:error, :not_available}
      id -> {:ok, id}
    end
  end

  defp now, do: NaiveDateTime.utc_now(:second)
end
