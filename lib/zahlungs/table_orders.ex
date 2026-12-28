defmodule Zahlungs.TableOrders do
  @moduledoc """
  Orders customers send from a table's QR code in a coffee shop (spec
  `docs/superpowers/specs/2026-12-16-pesan-meja-design.md`). Everything comes
  from the token: the table, its store and organization; the customer only
  gives a name, quantities, options and notes. Changes are broadcast on
  `"table_orders:store:<id>"`.
  """
  import Ecto.Query

  alias Zahlungs.Catalog.Product
  alias Zahlungs.{Catalog, LocalTime, MenuOptions, Promotions, Repo, Scope, Shifts, Tables}
  alias Zahlungs.Promotions.Promotion
  alias Zahlungs.Shifts.Shift
  alias Zahlungs.Stores.Store
  alias Zahlungs.TableOrders.{Item, ItemOption, Order}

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
  The store's active menu items for the order page: `%{product, groups, price,
  from?, offers}`. `groups` are the option groups on offer; `price` is today's,
  after promotions, for the cheapest way to have it, and `from?` says a choice
  can make it dearer; `offers` name the "buy X, get Y free" ones it is in, which
  the price doesn't have. Shown only; the sale prices it again.
  """
  def menu(store) do
    scope = Scope.for_store(store)

    products = Catalog.list_products(scope, kind: "menu", active: true)
    promotions = Promotions.active_for(store, LocalTime.today(store))

    groups = products |> Enum.map(& &1.id) |> MenuOptions.groups_for()

    products
    |> Enum.map(fn product ->
      groups = MenuOptions.offered(groups[product.id] || [])
      price = Decimal.add(product.price, MenuOptions.cheapest(groups))

      # One by one: together the menu would count as one cart, and "buy X, get
      # Y free" would make some of it free.
      [%{discount: discount}] =
        Promotions.apply([%{product: product, quantity: 1, unit_price: price}], promotions)

      %{
        product: product,
        groups: groups,
        price: Decimal.sub(price, discount),
        from?: MenuOptions.dearer?(groups),
        offers: Promotions.offers(product, promotions)
      }
    end)
  end

  @doc """
  What today's minimum-spend promotions offer in the store, the lowest spend
  first, each text once. They go by the whole note, so `menu/1`'s prices don't
  have them.
  """
  def spend_offers(store) do
    store
    |> Promotions.active_for(LocalTime.today(store))
    |> Enum.filter(&Promotion.spend?/1)
    |> Enum.sort_by(& &1.min_spend, Decimal)
    |> Enum.map(&Promotion.offer/1)
    |> Enum.uniq()
  end

  @doc """
  Places an order for the table of `token`. `lines` is a list of
  `%{product_id, quantity, option_ids, note}` (text or integers, the last two
  optional) or a map of product ids to quantities.

  A line of 0 is left out, and so is a blank one; but a blank one with a note or
  an option is `{:quantity_needed, name}` (leave out the defaults nobody chose).
  The options follow `Zahlungs.MenuOptions.fit/2`: `{:options_changed, name}`,
  `{:options_missing, name, groups}`.
  """
  def place(token, name, lines) do
    with {:ok, %{table: table, store: store}} <- Tables.get_by_token(token),
         :ok <- enter(store),
         {:ok, name} <- check_name(name),
         {:ok, lines} <- parse_lines(lines),
         {:ok, lines} <- check_lines(lines) do
      fn -> insert_order(table, store, name, lines) end
      |> Repo.transaction()
      |> tap(&broadcast_ok/1)
    end
  end

  defp insert_order(table, store, name, lines) do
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

    for line <- lines do
      Repo.insert!(%Item{
        table_order_id: order.id,
        product_id: line.product.id,
        name: line.product.name,
        quantity: line.quantity,
        note: line.note,
        options: Enum.map(line.options, &%ItemOption{option_id: &1.id, name: &1.name})
      })
    end

    Repo.preload(order, items: items())
  end

  defp items do
    options = from(o in ItemOption, order_by: o.id)
    from(i in Item, order_by: i.id, preload: [options: ^options])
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

    # Characters as the database counts them: a letter may be made of several.
    if name != "" and byte_size(name) <= 4 * @max_name and
         length(String.codepoints(name)) <= @max_name,
       do: {:ok, name},
       else: {:error, :name_required}
  end

  defp check_name(_name), do: {:error, :name_required}

  defp parse_lines(lines) when is_map(lines) do
    lines |> Enum.map(fn {id, q} -> %{product_id: id, quantity: q} end) |> parse_lines()
  end

  defp parse_lines(lines) when is_list(lines) do
    lines = lines |> Enum.map(&parse_line/1) |> Enum.reject(&(&1.quantity == 0))

    cond do
      Enum.any?(lines, &(&1.quantity == :invalid)) -> {:error, :invalid_quantity}
      Enum.count(lines, & &1.quantity) > @max_lines -> {:error, :too_many_lines}
      true -> {:ok, lines}
    end
  end

  defp parse_lines(_lines), do: {:error, :empty}

  # An option id that isn't one becomes 0, which no menu item has.
  defp parse_line(line) do
    %{
      product_id: whole_id(line.product_id),
      quantity: quantity(line.quantity),
      option_ids: Enum.map(line[:option_ids] || [], &(whole_id(&1) || 0)),
      note: line[:note]
    }
  end

  # nil: left blank.
  defp quantity(nil), do: nil
  defp quantity(q) when is_integer(q) and q >= 0 and q <= @max_quantity, do: q
  defp quantity(q) when is_integer(q), do: :invalid

  defp quantity(text) when is_binary(text) do
    case String.trim(text) do
      "" -> nil
      trimmed -> quantity(whole(trimmed) || :invalid)
    end
  end

  defp quantity(_q), do: :invalid

  defp whole_id(id) when is_integer(id) and id > 0 and id <= @max_id, do: id

  defp whole_id(text) when is_binary(text), do: whole_id(whole(text))
  defp whole_id(_id), do: nil

  # More than 19 digits is no number we take, and slow to read.
  defp whole(text) when byte_size(text) <= 19 do
    case Integer.parse(text) do
      {number, ""} -> number
      _ -> nil
    end
  end

  defp whole(_text), do: nil

  # The lines with a quantity, as `%{product, quantity, options, note}`; or the
  # first thing that is wrong.
  defp check_lines(lines) do
    products = menu_products(lines)
    groups = products |> Map.keys() |> MenuOptions.groups_for()

    checked =
      lines
      |> Enum.map(&check_line(&1, products[&1.product_id], groups[&1.product_id] || []))
      |> Enum.reject(&is_nil/1)

    cond do
      error = Enum.find(checked, &match?({:error, _}, &1)) -> error
      checked == [] -> {:error, :empty}
      true -> {:ok, checked}
    end
  end

  defp check_line(%{quantity: nil}, nil, _groups), do: nil
  defp check_line(_line, nil, _groups), do: {:error, :not_on_menu}

  defp check_line(%{quantity: nil} = line, product, _groups) do
    if line.option_ids != [] or MenuOptions.clean_note(line.note) != {:ok, nil},
      do: {:error, {:quantity_needed, product.name}}
  end

  defp check_line(line, product, groups) do
    fit = MenuOptions.fit(groups, line.option_ids)

    with {:ok, note} <- MenuOptions.clean_note(line.note) do
      cond do
        fit.dropped? -> {:error, {:options_changed, product.name}}
        fit.missing != [] -> {:error, {:options_missing, product.name, fit.missing}}
        true -> %{product: product, quantity: line.quantity, options: fit.options, note: note}
      end
    end
  end

  # The organization's active menu products among the lines', by id.
  defp menu_products(lines) do
    ids = for %{product_id: id} when id != nil <- lines, uniq: true, do: id

    Map.new(
      Repo.all(
        from p in Product,
          where: p.id in ^ids and p.kind == "menu" and p.active and is_nil(p.deleted_at)
      ),
      &{&1.id, &1}
    )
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
            preload: [items: ^items()]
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
    |> Repo.preload(items: items())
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
    case whole_id(id) do
      nil -> {:error, :not_available}
      id -> {:ok, id}
    end
  end

  defp now, do: NaiveDateTime.utc_now(:second)
end
