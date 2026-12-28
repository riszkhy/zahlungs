defmodule Zahlungs.Sales do
  @moduledoc """
  The Sales context: cashier transactions.

  `create_sale/3` is the heart of the POS — it records a sale and its line items
  and decrements product stock atomically inside a single transaction, refusing
  to oversell.
  """

  import Ecto.Query, warn: false
  alias Ecto.Multi
  alias Zahlungs.{Barista, LocalTime, Organizations, TransferAccounts}
  alias Zahlungs.Repo

  alias Zahlungs.Accounts.User
  alias Zahlungs.Catalog.{Product, ProductStock}
  alias Zahlungs.Sales.{Sale, SaleItem, SaleItemOption}
  alias Zahlungs.Scope
  alias Zahlungs.Shifts
  alias Zahlungs.Stores
  alias Zahlungs.MenuOptions
  alias Zahlungs.TableOrders

  # What a receipt shows of a sale.
  @shown_with [:user, :store, :customer, :barista_order, items: [:product, :options]]

  @doc """
  Records a sale from a cart.

    * `user` - the cashier (`%Accounts.User{}`)
    * `cart` - list of `%{product_id: id, quantity: qty}`; a menu item's line may
      have `option_ids` and a `note`. Equal lines are recorded as one.
    * `payment` - map with `:amount_paid`, `:discount`, `:tax` (strings/numbers/Decimal);
      `:client_ref` is the cart's key (a UUID), if it has one

  Returns `{:ok, sale}` (preloaded with items + products) or one of:
  `{:error, :empty_cart}`, `{:error, :invalid_discount}` (negative or above
  the subtotal), `{:error, :invalid_tax}` (negative),
  `{:error, :insufficient_payment}`, `{:error, :payment_method_off}` (not one the
  organization takes), `{:error, :no_open_shift}`, `{:error, {:insufficient_stock, product_name}}`,
  `{:error, {:options_changed, product_name}}` (its options don't hold: see
  `Zahlungs.MenuOptions.fit/2`), `{:error, :note_too_long}`,
  `{:error, :transfer_account_required | :transfer_account_off | :transfer_account_changed}` (a transfer
  needs `transfer_account_id`, an active account of the organization, whose
  `Zahlungs.TransferAccounts.label/1` the sale keeps as `transfer_to`).

  **One cart, at most one sale.** A `client_ref` the shift's store already has a
  sale for gives `{:error, {:already_recorded, sale}}`, that sale preloaded like
  a new one, and changes nothing: the cart was sent again because the first
  answer got lost. It is an error so nobody takes it for a new sale.

  The sale is recorded on the cashier's open shift, which is looked up and
  locked here (never taken from the caller), so a sale can't land on a closed
  shift or on none at all. The shift also decides the **store**: the sale
  belongs to the shift's store and takes its stock from there.

  Stock is decremented with a guarded `UPDATE ... WHERE stock >= qty`, so the
  whole transaction rolls back (no sale, no stock change) if any item would
  oversell.
  """
  def create_sale(user, cart, payment \\ %{})

  def create_sale(_user, [], _payment), do: {:error, :empty_cart}

  def create_sale(user, cart, payment) do
    # The cashier decides whose catalog and stock this is.
    Repo.put_org_id(user.organization_id)

    # Asked before the transaction: a credit sale must lock its customer ahead
    # of any plain read inside it.
    with :ok <- check_method(user, payment) do
      case build_items(cart) do
        {:ok, []} -> {:error, :empty_cart}
        {:ok, items} -> do_create_sale(user, items, payment)
        error -> error
      end
    end
  end

  defp check_method(user, payment) do
    (payment[:payment_method] || payment["payment_method"])
    |> Organizations.check_payment_method(Organizations.payment_methods(user.organization_id))
  end

  # Works out the money side of a sale and rejects amounts that make no sense:
  # a discount must be between 0 and the subtotal (a negative one would silently
  # raise the price), and tax can't be negative.
  defp compute_totals(items, payment) do
    discount = to_decimal(payment[:discount] || payment["discount"])
    tax = to_decimal(payment[:tax] || payment["tax"])
    subtotal = Enum.reduce(items, Decimal.new(0), &Decimal.add(&2, &1.line_total))

    cond do
      Decimal.negative?(discount) or Decimal.gt?(discount, subtotal) ->
        {:error, :invalid_discount}

      Decimal.negative?(tax) ->
        {:error, :invalid_tax}

      true ->
        total = subtotal |> Decimal.sub(discount) |> Decimal.add(tax)
        settle(payment, %{subtotal: subtotal, discount: discount, tax: tax, total: total})
    end
  end

  # Non-cash payments (QRIS/card/transfer) are settled for the exact total, so
  # there is no tendered amount to validate and no change to give. Only cash
  # payments must cover the total and can produce change.
  defp settle(payment, %{total: total} = totals) do
    payment_method = payment[:payment_method] || payment["payment_method"] || "cash"
    totals = Map.put(totals, :payment_method, payment_method)

    if payment_method == "credit" do
      settle_credit(payment, totals)
    else
      settle_paid(payment, payment_method, totals, total)
    end
  end

  # Credit (piutang): the down payment is cash, less than the total (paying it
  # all is a cash sale); the rest is owed by the customer until the due date.
  # The limit and the due date against the store's today are checked inside
  # the sale's transaction (check_credit/2).
  defp settle_credit(payment, %{total: total} = totals) do
    down_payment = to_decimal(payment[:amount_paid] || payment["amount_paid"])

    with {:ok, customer_id} <- credit_customer(payment[:customer_id] || payment["customer_id"]),
         true <- not Decimal.negative?(down_payment) and Decimal.lt?(down_payment, total),
         {:ok, due_date} <- due_date(payment[:due_date] || payment["due_date"]) do
      {:ok,
       Map.merge(totals, %{
         amount_paid: down_payment,
         change_due: Decimal.new(0),
         customer_id: customer_id,
         due_date: due_date
       })}
    else
      false -> {:error, :down_payment_too_high}
      error -> error
    end
  end

  defp credit_customer(id) when is_integer(id), do: {:ok, id}

  defp credit_customer(id) when is_binary(id) do
    case Integer.parse(id) do
      {id, ""} -> {:ok, id}
      _ -> {:error, :customer_required}
    end
  end

  defp credit_customer(_id), do: {:error, :customer_required}

  defp due_date(%Date{} = date), do: {:ok, date}

  defp due_date(text) when is_binary(text) do
    case Date.from_iso8601(String.trim(text)) do
      {:ok, date} -> {:ok, date}
      {:error, _} -> {:error, :invalid_due_date}
    end
  end

  defp due_date(_), do: {:error, :invalid_due_date}

  defp settle_paid(payment, payment_method, totals, total) do
    if payment_method == "cash" do
      amount_paid = to_decimal(payment[:amount_paid] || payment["amount_paid"])

      if Decimal.lt?(amount_paid, total),
        do: {:error, :insufficient_payment},
        else:
          {:ok,
           Map.merge(totals, %{
             amount_paid: amount_paid,
             change_due: Decimal.sub(amount_paid, total)
           })}
    else
      {:ok, Map.merge(totals, %{amount_paid: total, change_due: Decimal.new(0)})}
    end
  end

  # The money side depends on the shift's store (its promotions and its
  # today), so it is worked out inside the transaction. A credit customer is
  # locked first of all, before any plain read: see
  # Customers.lock_for_credit/2.
  # A table order's table and name, copied onto its sale.
  defp table_fields(nil), do: %{}

  defp table_fields(order),
    do: %{table_number: order.table_number, order_name: order.customer_name}

  defp do_create_sale(user, items, payment) do
    Multi.new()
    |> Multi.run(:customer, fn _repo, _changes -> lock_credit_customer(payment) end)
    |> Multi.run(:shift, fn _repo, _changes -> Shifts.lock_current_shift(user) end)
    # Before the table order, which a recorded cart has already paid.
    |> Multi.run(:not_recorded, fn _repo, %{shift: shift} ->
      check_not_recorded(shift.store_id, client_ref(payment))
    end)
    |> Multi.run(:table_order, fn _repo, _changes ->
      TableOrders.lock_for_sale(user, payment[:table_order_id] || payment["table_order_id"])
    end)
    |> Multi.run(:transfer, fn _repo, _changes ->
      TransferAccounts.lock_for(
        payment[:payment_method] || payment["payment_method"],
        payment[:transfer_account_id] || payment["transfer_account_id"],
        payment[:transfer_expected] || payment["transfer_expected"]
      )
    end)
    |> Multi.run(:store, fn _repo, %{shift: shift} -> {:ok, Stores.get_store!(shift.store_id)} end)
    |> Multi.run(:menu, fn _repo, %{store: store} -> check_menu_items(items, store) end)
    |> Multi.run(:options, fn _repo, _changes -> check_options(items) end)
    |> Multi.run(:priced, fn _repo, %{store: store} -> {:ok, price_items(items, store)} end)
    |> Multi.run(:totals, fn _repo, %{priced: priced} ->
      totals_for(user, priced.items, payment)
    end)
    |> Multi.run(:due_date, fn _repo, %{store: store, totals: totals} ->
      check_due_date(totals, store)
    end)
    |> Multi.run(:credit_limit, fn _repo, %{customer: customer, totals: totals} ->
      check_credit_limit(customer, totals)
    end)
    |> Multi.insert(:sale, fn %{
                                shift: shift,
                                store: store,
                                priced: priced,
                                totals: totals,
                                transfer: transfer,
                                table_order: table_order
                              } ->
      %Sale{}
      |> Sale.changeset(
        Map.merge(totals, %{
          user_id: user.id,
          status: "completed",
          shift_id: shift.id,
          store_id: store.id,
          client_ref: client_ref(payment),
          code: generate_code(store)
        })
      )
      |> Ecto.Changeset.change(priced.spend)
      |> Ecto.Changeset.change(transfer)
      |> Ecto.Changeset.change(table_fields(table_order))
    end)
    |> insert_items_and_decrement_stock(items)
    |> Multi.run(:table_order_paid, fn _repo, %{table_order: order, sale: sale} ->
      TableOrders.mark_paid(order, sale)
    end)
    |> Multi.run(:barista_order, fn _repo, %{sale: sale, store: store} ->
      join_barista_queue(sale, store, items)
    end)
    # Cashiers paying at once meet at a product's stock or at the store's queue
    # number: the later one runs again (the products, read before, are not).
    |> Repo.retry_transaction()
    |> case do
      {:ok, %{sale: sale} = changes} ->
        tell_other_screens(changes)
        {:ok, Repo.preload(sale, @shown_with)}

      # The same cart sent twice at once: the later one waited for the shift with
      # an old view of the sales, and meets the first one's at the unique index.
      {:error, :sale, %Ecto.Changeset{} = changeset, %{shift: shift}} ->
        {:error, recorded_meanwhile(shift.store_id, client_ref(payment), changeset)}

      {:error, _step, reason, _changes} ->
        {:error, reason}
    end
  end

  defp tell_other_screens(%{sale: sale, table_order: order, barista_order: barista_order}) do
    if order, do: TableOrders.changed(order.store_id)
    if barista_order, do: Barista.changed(sale.store_id)
  end

  defp client_ref(payment), do: payment[:client_ref] || payment["client_ref"]

  defp check_not_recorded(store_id, key) do
    case recorded(store_id, key) do
      nil -> {:ok, nil}
      sale -> {:error, {:already_recorded, sale}}
    end
  end

  defp recorded_meanwhile(store_id, key, changeset) do
    case recorded(store_id, key) do
      nil -> changeset
      sale -> {:already_recorded, sale}
    end
  end

  defp recorded(_store_id, nil), do: nil

  defp recorded(store_id, key),
    do: Sale |> Repo.get_by(store_id: store_id, client_ref: key) |> Repo.preload(@shown_with)

  # A credit sale's customer, locked as the transaction's first read so the
  # limit check further on sees what another tablet just committed. An id
  # that doesn't parse is left to settle_credit/2 (:customer_required).
  defp lock_credit_customer(payment) do
    method = payment[:payment_method] || payment["payment_method"]

    with "credit" <- method,
         {:ok, id} <- credit_customer(payment[:customer_id] || payment["customer_id"]) do
      Zahlungs.Customers.lock_credit_customer(id)
    else
      _ -> {:ok, nil}
    end
  end

  # Its debt (total less the down payment) must keep it within its limit.
  defp check_credit_limit(nil, _totals), do: {:ok, nil}

  defp check_credit_limit(customer, totals) do
    with :ok <-
           Zahlungs.Customers.check_credit_limit(
             customer,
             Decimal.sub(totals.total, totals.amount_paid)
           ),
         do: {:ok, customer}
  end

  # Each line's promotion, as running today in the shift's store, then the
  # note's (`spend`, as the sale keeps it). A line keeps its discount and its
  # share of the note's, and line_total becomes net of both.
  defp price_items(items, store) do
    promotions = Zahlungs.Promotions.active_for(store, LocalTime.today(store))

    {items, spend} =
      items
      |> Enum.map(
        &Map.put(&1, :product, %{
          id: &1.product_id,
          category_id: &1.category_id,
          consignment: &1.consignment
        })
      )
      |> Zahlungs.Promotions.apply(promotions)
      |> Zahlungs.Promotions.spend(promotions)

    %{items: Enum.map(items, &%{&1 | line_total: net(&1)}), spend: spend}
  end

  defp net(item),
    do: item.line_total |> Decimal.sub(item.discount) |> Decimal.sub(item.spend_discount)

  defp totals_for(user, items, payment) do
    with :ok <- as_on_screen(items, payment),
         {:ok, totals} <- compute_totals(items, payment),
         :ok <- within_cashier_limit(user, totals) do
      {:ok, totals}
    end
  end

  # The total the cashier's screen showed, when it sends one: a promotion or
  # a price that changed since must not change what the customer pays without
  # the cashier seeing it. Checked first, so it isn't reported as, say, an
  # amount paid short of a total the cashier never saw.
  defp as_on_screen(items, payment) do
    case payment[:expected_total] || payment["expected_total"] do
      nil ->
        :ok

      expected ->
        total =
          items
          |> Enum.reduce(Decimal.new(0), &Decimal.add(&2, &1.line_total))
          |> Decimal.sub(to_decimal(payment[:discount] || payment["discount"]))
          |> Decimal.add(to_decimal(payment[:tax] || payment["tax"]))

        if Decimal.equal?(total, to_decimal(expected)), do: :ok, else: {:error, :prices_changed}
    end
  end

  # An organization may limit what a cashier takes off by hand, in percent of
  # the subtotal (after promotions). Admins aren't limited.
  defp within_cashier_limit(%User{role: "admin"}, _totals), do: :ok

  defp within_cashier_limit(%User{} = user, %{discount: discount, subtotal: subtotal}) do
    case Zahlungs.Promotions.cashier_discount_limit(user.organization_id) do
      nil ->
        :ok

      limit ->
        most = subtotal |> Decimal.mult(limit) |> Decimal.div(100)
        if Decimal.gt?(discount, most), do: {:error, :discount_over_limit}, else: :ok
    end
  end

  # Its due date can't be before the today of the shift's store.
  defp check_due_date(%{payment_method: "credit", due_date: due_date}, store) do
    if Date.before?(due_date, LocalTime.today(store)),
      do: {:error, :invalid_due_date},
      else: {:ok, due_date}
  end

  defp check_due_date(_totals, _store), do: {:ok, nil}

  # Human-readable, collision-resistant invoice code: store code + INV +
  # timestamp (store-local) + random hex.
  defp generate_code(store) do
    ts = Calendar.strftime(LocalTime.now(store), "%y%m%d%H%M%S")
    suffix = :crypto.strong_rand_bytes(2) |> Base.encode16()
    "#{store.code}-INV#{ts}#{suffix}"
  end

  # Menu items (no stock) sell only in a coffee store, at most
  # Product.menu_max_quantity/0 to a line. The store is the locked shift's.
  defp check_menu_items(items, store) do
    menu = Enum.filter(items, &(&1.kind == "menu"))

    cond do
      menu == [] ->
        {:ok, :none}

      Stores.business_type(store) == "retail" ->
        {:error, {:not_sold_here, hd(menu).name}}

      Enum.any?(menu, &(&1.quantity > Product.menu_max_quantity())) ->
        {:error, :quantity_too_large}

      true ->
        {:ok, :checked}
    end
  end

  # Every line's options hold, and none a menu item needs is missing.
  defp check_options(items) do
    case Enum.find(items, &(&1.missing != [] or &1.dropped?)) do
      nil -> {:ok, :checked}
      item -> {:error, {:options_changed, item.name}}
    end
  end

  defp insert_items_and_decrement_stock(multi, items) do
    Enum.reduce(items, multi, fn item, multi ->
      multi
      |> Multi.insert({:item, item.line}, fn %{sale: sale, priced: priced} ->
        item = Enum.find(priced.items, &(&1.line == item.line))

        SaleItem.changeset(%SaleItem{}, %{
          sale_id: sale.id,
          product_id: item.product_id,
          quantity: item.quantity,
          unit_price: item.unit_price,
          purchase_price: item.purchase_price,
          line_total: item.line_total,
          consignment: item.consignment,
          supplier_id: item.supplier_id,
          discount: item.discount,
          spend_discount: item.spend_discount,
          promotion_id: item.promotion_id,
          promotion_name: item.promotion_name,
          stocked: item.kind == "goods",
          note: item.note
        })
      end)
      |> Multi.insert_all({:options, item.line}, SaleItemOption, fn changes ->
        option_rows(changes[{:item, item.line}], item.options)
      end)
      |> Multi.run({:stock, item.line}, fn repo, %{store: store} ->
        take_stock(repo, store.id, item)
      end)
    end)
  end

  defp option_rows(sale_item, options) do
    for option <- options do
      %{
        sale_item_id: sale_item.id,
        option_id: option.id,
        group_name: option.group,
        name: option.name,
        price: option.price,
        cost: option.cost
      }
    end
  end

  # Menu items take no stock.
  defp take_stock(_repo, _store_id, %{kind: "menu"}), do: {:ok, 0}
  defp take_stock(repo, store_id, item), do: decrement_stock(repo, store_id, item)

  # Guarded decrement of the store's stock: only succeeds while enough is left
  # (a store with no stock row for the product has none).
  defp decrement_stock(repo, store_id, item) do
    {count, _} =
      repo.update_all(
        from(ps in ProductStock,
          where:
            ps.store_id == ^store_id and ps.product_id == ^item.product_id and
              ps.stock >= ^item.quantity
        ),
        inc: [stock: -item.quantity]
      )

    if count == 1, do: {:ok, count}, else: {:error, {:insufficient_stock, item.name}}
  end

  # Merges equal lines and snapshots the product as it is now (prices, and
  # whether it is a consignment item and whose); drops lines whose product no
  # longer exists or whose quantity is not positive. Lines are equal with the
  # same product, options and note; goods have neither, so a product's stock is
  # taken once. They are numbered (`line`) in product order: every sale then
  # locks the stock rows in the same order.
  defp build_items(cart) do
    ids = cart |> Enum.map(& &1.product_id) |> Enum.uniq()
    products = Repo.all(from p in Product, where: p.id in ^ids) |> Map.new(&{&1.id, &1})
    groups = MenuOptions.groups_for(for {id, %{kind: "menu"}} <- products, do: id)

    with {:ok, lines} <- cart_lines(cart, products) do
      {:ok,
       lines
       |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
       |> Enum.map(fn {key, quantities} -> {key, Enum.sum(quantities)} end)
       |> Enum.filter(fn {_key, quantity} -> quantity > 0 end)
       |> Enum.sort_by(fn {{id, _, _} = key, _} ->
         {id, Enum.find_index(lines, &(elem(&1, 0) == key))}
       end)
       |> Enum.with_index(1)
       |> Enum.map(fn {{{id, option_ids, note}, quantity}, line} ->
         products[id]
         |> snapshot(quantity, MenuOptions.fit(groups[id] || [], option_ids))
         |> Map.merge(%{line: line, note: note})
       end)}
    end
  end

  # The cart as `{{product_id, option_ids, note}, quantity}`.
  defp cart_lines(cart, products) do
    lines = for line <- cart, product = products[line.product_id], do: cart_line(line, product)

    Enum.find(lines, {:ok, lines}, &match?({:error, _}, &1))
  end

  defp cart_line(line, product) do
    with {:ok, note} <- MenuOptions.clean_note(line[:note]) do
      option_ids = (line[:option_ids] || []) |> Enum.uniq() |> Enum.sort()
      {{product.id, option_ids, if(product.kind == "menu", do: note)}, line.quantity}
    end
  end

  defp snapshot(product, quantity, fit) do
    unit_price = Decimal.add(product.price, MenuOptions.extra(fit.options, :price))

    %{
      product_id: product.id,
      name: product.name,
      quantity: quantity,
      unit_price: unit_price,
      purchase_price: Decimal.add(product.purchase_price, MenuOptions.extra(fit.options, :cost)),
      line_total: Decimal.mult(unit_price, quantity),
      consignment: product.consignment,
      supplier_id: if(product.consignment, do: product.supplier_id),
      category_id: product.category_id,
      kind: product.kind,
      options: fit.options,
      missing: fit.missing,
      dropped?: fit.dropped?
    }
  end

  @doc """
  Returns/refunds a completed sale: restores stock for each item and marks the
  sale as `returned`, atomically. Returns `{:error, :already_returned}` if the
  sale is no longer `completed` (already returned or voided).

  The status is re-checked under a row lock, not read from the given struct, so
  two concurrent requests can't both restore the stock.

  ## Where the refunded cash comes from

  While the sale's shift is still open, the sale simply stops counting toward
  that shift's expected cash. Once that shift is closed its figures are final,
  so the refund is recorded instead as a `refund` cash-out on the open shift of
  `refunded_by` (the user handing the money back), if they have one. Non-cash
  sales never touch a drawer.
  """
  def return_sale(%Sale{} = sale, refunded_by \\ nil) do
    sale = Repo.preload(sale, :items)

    Multi.new()
    |> Multi.run(:locked, fn _repo, _changes -> lock_completed(sale, :already_returned) end)
    |> Multi.run(:shift, fn _repo, %{locked: locked} -> {:ok, lock_sale_shift(locked)} end)
    |> Multi.run(:refund, fn _repo, %{locked: locked, shift: shift} ->
      record_refund(locked, shift, refunded_by)
    end)
    |> Multi.update(:sale, fn %{shift: shift} ->
      Sale.return_changeset(sale, shift_closed?(shift))
    end)
    |> restore_stock(sale)
    |> Repo.transaction()
    |> case do
      {:ok, %{sale: returned}} -> {:ok, tell_barista(returned)}
      {:error, _step, reason, _changes} -> {:error, reason}
    end
  end

  @doc """
  Voids a completed sale to correct a cashier input error: restores stock and
  marks the sale `void` with a reason and the acting user, atomically.

  A cashier may only void a sale whose shift is still open; once the shift is
  closed, voiding requires an admin. Returns:

    * `{:error, :not_voidable}` - the sale is not in `completed` status
    * `{:error, :shift_closed}` - shift already closed and the user isn't admin
  """
  def void_sale(%Sale{} = sale, %User{} = user, reason) do
    sale = Repo.preload(sale, :items)

    Multi.new()
    |> Multi.run(:locked, fn _repo, _changes -> lock_completed(sale, :not_voidable) end)
    |> Multi.run(:shift, fn _repo, %{locked: locked} -> check_shift_allows_void(locked, user) end)
    |> Multi.update(:sale, fn %{shift: shift} ->
      Sale.void_changeset(sale, user.id, reason, shift_closed?(shift))
    end)
    |> restore_stock(sale)
    |> Repo.transaction()
    |> case do
      {:ok, %{sale: voided}} -> {:ok, tell_barista(voided)}
      {:error, _step, err, _changes} -> {:error, err}
    end
  end

  # Only menu items are made.
  defp join_barista_queue(sale, store, items) do
    if Enum.any?(items, &(&1.kind == "menu")),
      do: Barista.enqueue(sale, store),
      else: {:ok, nil}
  end

  # Its order may still be waiting to be made.
  defp tell_barista(sale) do
    Barista.changed(sale.store_id)
    sale
  end

  # Locks the sale row and confirms it is still `completed` in the database. The
  # struct a caller holds may be stale (another tab, a double click), and acting
  # on it would restore the stock twice.
  defp lock_completed(%Sale{id: id}, error) do
    case Repo.one(from s in Sale, where: s.id == ^id, lock: "FOR UPDATE") do
      %Sale{status: "completed"} = locked -> {:ok, locked}
      _ -> {:error, error}
    end
  end

  # The sale's shift is locked too, so a return or void can't slip in while the
  # shift is being closed and leave its expected cash out of date.
  defp lock_sale_shift(%Sale{shift_id: nil}), do: nil
  defp lock_sale_shift(%Sale{shift_id: shift_id}), do: Shifts.lock_shift(shift_id)

  defp shift_closed?(shift), do: not is_nil(shift) and shift.status == "closed"

  defp check_shift_allows_void(%Sale{} = sale, %User{} = user) do
    shift = lock_sale_shift(sale)

    if shift_closed?(shift) and user.role != "admin",
      do: {:error, :shift_closed},
      else: {:ok, shift}
  end

  # Cash handed back for a sale whose shift is no longer open (closed, or a sale
  # from before shifts existed) leaves the drawer of whoever processes the
  # return, so it is booked there as a cash-out.
  # A credit sale took only its down payment in cash: that is what goes back.
  defp record_refund(%Sale{payment_method: method} = sale, shift, %User{} = refunded_by)
       when method in ["cash", "credit"] do
    cash = if method == "credit", do: sale.amount_paid, else: sale.total

    with true <- (is_nil(shift) or shift_closed?(shift)) and Decimal.gt?(cash, 0),
         {:ok, drawer} <- Shifts.lock_current_shift(refunded_by) do
      Shifts.add_cash_movement(drawer, %{
        "category" => "refund",
        "amount" => cash,
        "note" => "Refund #{sale.code}"
      })
    else
      _ -> {:ok, nil}
    end
  end

  defp record_refund(%Sale{}, _shift, _refunded_by), do: {:ok, nil}

  # Puts the items back into the stock of the store that sold them — not the
  # store of whoever processes the return.
  defp restore_stock(multi, %Sale{store_id: store_id, items: items}) do
    Enum.reduce(items, multi, fn item, multi ->
      # Only what the sale took out of stock goes back (the copy on the line).
      if item.product_id && item.stocked do
        Multi.insert(
          multi,
          {:restore, item.id},
          %ProductStock{store_id: store_id, product_id: item.product_id, stock: item.quantity},
          on_conflict: [inc: [stock: item.quantity]]
        )
      else
        multi
      end
    end)
  end

  ## Queries
  #
  # Everything below is read through a scope: a cashier sees their store's
  # sales, an admin the store they picked or all of them.

  # One store, or — for an admin looking at all stores — every store of their
  # organization. Never unfiltered: these tables are shared by all owners.
  defp for_store(query, scope) do
    case Scope.store_id(scope) do
      nil -> where(query, [s], s.store_id in ^Zahlungs.Stores.store_ids())
      store_id -> where(query, [s], s.store_id == ^store_id)
    end
  end

  @doc """
  Lists recent sales (most recent first), preloading the cashier and items.

  ## Options
    * `:limit` - max rows (default 50)
    * `:offset` - rows to skip, for paging (default 0)
    * `:date` - a `%Date{}` to restrict to sales recorded on that (shop-local) day
  """
  def list_sales(%Scope{} = scope, opts \\ []) do
    limit = opts[:limit] || 50
    offset = opts[:offset] || 0

    Sale
    |> for_store(scope)
    |> filter_on_date(opts[:date], scope)
    |> order_by(desc: :inserted_at, desc: :id)
    |> limit(^limit)
    |> offset(^offset)
    |> preload([:user, :store, :items])
    |> Repo.all()
  end

  @doc "Counts sales matching the same `:date` filter as `list_sales/2`."
  def count_sales(%Scope{} = scope, opts \\ []) do
    Sale
    |> for_store(scope)
    |> filter_on_date(opts[:date], scope)
    |> Repo.aggregate(:count)
  end

  defp filter_on_date(query, nil, _scope), do: query

  defp filter_on_date(query, %Date{} = date, scope) do
    {start, finish} = LocalTime.day_range(date, date, scope.store)
    where(query, [s], s.inserted_at >= ^start and s.inserted_at <= ^finish)
  end

  @doc """
  Gets a sale with its items (and their products), cashier and store. Raises
  `Ecto.NoResultsError` if it belongs to another store than the scope's.
  """
  def get_sale!(%Scope{} = scope, id) do
    Sale
    |> for_store(scope)
    |> Repo.get!(id)
    |> Repo.preload(@shown_with)
  end

  @doc """
  The sale made from the cart with this key in the scope's store, preloaded like
  `create_sale/3`'s, or nil (also without a key or a store).
  """
  def get_sale_by_client_ref(%Scope{} = scope, key) do
    if store_id = Scope.store_id(scope), do: recorded(store_id, key)
  end

  @doc "Returns `%{count: integer, total: Decimal}` for sales recorded today (shop-local)."
  def sales_summary_today(%Scope{} = scope) do
    today = LocalTime.today(scope.store)
    query = completed_sales(scope, today, today)

    %{
      count: Repo.aggregate(query, :count),
      total: Repo.aggregate(query, :sum, :total) || Decimal.new(0)
    }
  end

  @doc """
  Today's completed sales per store: every active store of the scope (only the
  scope's store when it has one), by name, `%{store, total, count}`, Rp 0
  included. Each store's "today" is on its own clock. One query.
  """
  def sales_today_by_store(%Scope{} = scope) do
    stores = if scope.store, do: [scope.store], else: Stores.list_active_stores()

    case stores do
      [] ->
        []

      stores ->
        in_today =
          Enum.reduce(stores, dynamic(false), fn store, acc ->
            today = LocalTime.today(store)
            {start, finish} = LocalTime.day_range(today, today, store)

            dynamic(
              [s],
              ^acc or
                (s.store_id == ^store.id and s.inserted_at >= ^start and
                   s.inserted_at <= ^finish)
            )
          end)

        totals =
          Repo.all(
            from s in Sale,
              where: s.status == "completed",
              where: ^in_today,
              group_by: s.store_id,
              select: {s.store_id, %{total: sum(s.total), count: count(s.id)}}
          )
          |> Map.new()

        Enum.map(stores, fn store ->
          row = Map.get(totals, store.id, %{total: 0, count: 0})
          %{store: store, total: to_decimal(row.total), count: row.count}
        end)
    end
  end

  ## Reporting

  # Completed sales of the scope's store(s) within the inclusive range of
  # shop-local dates. With a store, days start and end on that store's clock;
  # across all stores, on the default one (see Zahlungs.LocalTime).
  defp completed_sales(scope, %Date{} = date_from, %Date{} = date_to) do
    {start, finish} = LocalTime.day_range(date_from, date_to, scope.store)

    from s in for_store(Sale, scope),
      where: s.status == "completed" and s.inserted_at >= ^start and s.inserted_at <= ^finish
  end

  @doc """
  Sales report metrics for the inclusive date range (completed sales only).

  Returns a map with: `:transactions`, `:items_sold`, `:revenue` (net total after
  discount/tax), `:discount`, `:tax`, `:gross_sales` (sum of line totals),
  `:cogs` (cost of goods sold from the purchase-price snapshot), `:gross_profit`.
  """
  def sales_report(%Scope{} = scope, %Date{} = date_from, %Date{} = date_to) do
    sales = completed_sales(scope, date_from, date_to)

    totals =
      Repo.one(
        from s in sales,
          select: %{
            transactions: count(s.id),
            revenue: coalesce(sum(s.total), 0),
            discount: coalesce(sum(s.discount), 0),
            tax: coalesce(sum(s.tax), 0),
            credit_total:
              coalesce(
                sum(
                  fragment("CASE WHEN ? = 'credit' THEN ? ELSE 0 END", s.payment_method, s.total)
                ),
                0
              )
          }
      )

    items =
      Repo.one(
        from s in sales,
          join: i in assoc(s, :items),
          select: %{
            items_sold: coalesce(sum(i.quantity), 0),
            gross_sales: coalesce(sum(i.line_total), 0),
            cogs: coalesce(sum(fragment("? * ?", i.purchase_price, i.quantity)), 0),
            promo_discount: coalesce(sum(i.discount + i.spend_discount), 0)
          }
      )

    gross_sales = to_decimal(items.gross_sales)
    cogs = to_decimal(items.cogs)

    %{
      transactions: totals.transactions,
      items_sold: items.items_sold,
      revenue: to_decimal(totals.revenue),
      discount: to_decimal(totals.discount),
      tax: to_decimal(totals.tax),
      # Sold on credit (piutang): in the revenue, not yet all received.
      credit_total: to_decimal(totals.credit_total),
      # What promotions took off (gross_sales is already net of it).
      promo_discount: to_decimal(items.promo_discount),
      gross_sales: gross_sales,
      cogs: cogs,
      gross_profit: Decimal.sub(gross_sales, cogs)
    }
  end

  @doc "Top-selling products by quantity for the date range (completed sales)."
  def top_products(%Scope{} = scope, %Date{} = date_from, %Date{} = date_to, limit \\ 10) do
    Repo.all(
      from s in completed_sales(scope, date_from, date_to),
        join: i in assoc(s, :items),
        left_join: p in assoc(i, :product),
        group_by: [i.product_id, p.name],
        order_by: [desc: sum(i.quantity)],
        limit: ^limit,
        select: %{
          name: p.name,
          quantity: coalesce(sum(i.quantity), 0),
          revenue: coalesce(sum(i.line_total), 0)
        }
    )
  end

  @doc "Per-category breakdown (completed sales) for the date range: category, quantity, revenue."
  def sales_by_category(%Scope{} = scope, %Date{} = date_from, %Date{} = date_to) do
    Repo.all(
      from s in completed_sales(scope, date_from, date_to),
        join: i in assoc(s, :items),
        left_join: p in assoc(i, :product),
        left_join: c in assoc(p, :category),
        group_by: c.name,
        order_by: [desc: sum(i.line_total)],
        select: %{
          category: c.name,
          quantity: coalesce(sum(i.quantity), 0),
          revenue: coalesce(sum(i.line_total), 0)
        }
    )
  end

  @doc """
  Consignment settlement per supplier for the date range (completed sales only,
  consignment items only). For each supplier returns the quantity sold, the
  revenue, the amount payable to the supplier (Σ snapshot purchase_price × qty),
  and the shop's margin (revenue − payable).

  Whether an item is consignment, and for which supplier, comes from the
  snapshot taken when it was sold, so later changes to the product don't alter
  past periods.
  """
  def consignment_settlement(%Scope{} = scope, %Date{} = date_from, %Date{} = date_to) do
    Repo.all(
      from s in completed_sales(scope, date_from, date_to),
        join: i in assoc(s, :items),
        join: sup in assoc(i, :supplier),
        where: i.consignment == true,
        group_by: [sup.id, sup.name],
        order_by: [desc: sum(i.line_total)],
        select: %{
          supplier_id: sup.id,
          supplier: sup.name,
          qty_sold: coalesce(sum(i.quantity), 0),
          revenue: coalesce(sum(i.line_total), 0),
          payable: coalesce(sum(fragment("? * ?", i.purchase_price, i.quantity)), 0)
        }
    )
    |> Enum.map(fn row ->
      revenue = to_decimal(row.revenue)
      payable = to_decimal(row.payable)

      %{row | revenue: revenue, payable: payable, qty_sold: to_int(row.qty_sold)}
      |> Map.put(:margin, Decimal.sub(revenue, payable))
    end)
  end

  @doc """
  Consignment statement per supplier: what was sold and paid within the date
  range, plus the balance still owed as of `date_to`.

  Each row has the period figures of `consignment_settlement/3` (`:qty_sold`,
  `:revenue`, `:payable`, `:margin`), `:paid` (payments made in the range) and
  `:outstanding`. The outstanding balance is cumulative — everything payable up
  to `date_to` minus everything paid up to `date_to` — because a payment rarely
  falls in the same period as the sales it settles. Suppliers with no activity
  in the range are still listed while a balance remains.

  With a store in the scope, only that store's sales and payments count; an
  admin looking at all stores gets the supplier's balance across them.
  """
  def consignment_statement(%Scope{} = scope, %Date{} = date_from, %Date{} = date_to) do
    period = Map.new(consignment_settlement(scope, date_from, date_to), &{&1.supplier_id, &1})
    paid_in_period = Shifts.consignment_payments_by_supplier(scope, date_from, date_to)
    payable_to_date = consignment_payable_to_date(scope, date_to)
    paid_to_date = Shifts.consignment_payments_to_date(scope, date_to)

    zero = Decimal.new(0)

    payable_to_date
    |> Map.merge(paid_to_date, fn _id, payable, paid -> Map.merge(paid, payable) end)
    |> Enum.map(fn {supplier_id, to_date} ->
      sold =
        Map.get(period, supplier_id, %{qty_sold: 0, revenue: zero, payable: zero, margin: zero})

      %{
        supplier_id: supplier_id,
        supplier: to_date.supplier,
        qty_sold: sold.qty_sold,
        revenue: sold.revenue,
        payable: sold.payable,
        margin: sold.margin,
        paid: Map.get(paid_in_period, supplier_id, zero),
        outstanding: Decimal.sub(Map.get(to_date, :payable, zero), Map.get(to_date, :paid, zero))
      }
    end)
    |> Enum.filter(fn row ->
      row.qty_sold > 0 or not Decimal.equal?(row.paid, zero) or
        not Decimal.equal?(row.outstanding, zero)
    end)
    |> Enum.sort_by(&{Decimal.to_float(Decimal.negate(&1.outstanding)), &1.supplier})
  end

  # Everything payable to each supplier for consignment items sold up to (and
  # including) `date_to`, as `%{supplier_id => %{supplier: name, payable: Decimal}}`.
  defp consignment_payable_to_date(scope, %Date{} = date_to) do
    {_start, finish} = LocalTime.day_range(date_to, date_to, scope.store)

    Repo.all(
      from s in for_store(Sale, scope),
        join: i in assoc(s, :items),
        join: sup in assoc(i, :supplier),
        where: s.status == "completed" and i.consignment == true and s.inserted_at <= ^finish,
        group_by: [sup.id, sup.name],
        select:
          {sup.id,
           %{
             supplier: sup.name,
             payable: coalesce(sum(fragment("? * ?", i.purchase_price, i.quantity)), 0)
           }}
    )
    |> Map.new(fn {id, row} -> {id, %{row | payable: to_decimal(row.payable)}} end)
  end

  defp to_int(%Decimal{} = d), do: Decimal.to_integer(d)
  defp to_int(n) when is_integer(n), do: n

  @doc "Daily breakdown (completed sales) for the date range: date, transactions, revenue."
  def sales_by_day(%Scope{} = scope, %Date{} = date_from, %Date{} = date_to) do
    offset = LocalTime.offset_seconds(scope.store)

    # Group on the shop-local calendar day, not the UTC one.
    Repo.all(
      from s in completed_sales(scope, date_from, date_to),
        group_by: selected_as(:day),
        order_by: selected_as(:day),
        select: %{
          date:
            selected_as(
              fragment("DATE(DATE_ADD(?, INTERVAL ? SECOND))", s.inserted_at, ^offset),
              :day
            ),
          transactions: count(s.id),
          revenue: coalesce(sum(s.total), 0)
        }
    )
  end

  @doc """
  Per-cashier breakdown (completed sales) for the date range: cashier (the
  name, or the email of one without a name), transactions, revenue.
  """
  def sales_by_cashier(%Scope{} = scope, %Date{} = date_from, %Date{} = date_to) do
    Repo.all(
      from s in completed_sales(scope, date_from, date_to),
        left_join: u in assoc(s, :user),
        group_by: [s.user_id, u.name, u.email],
        order_by: [desc: sum(s.total)],
        select: %{
          cashier: coalesce(fragment("NULLIF(?, '')", u.name), u.email),
          transactions: count(s.id),
          revenue: coalesce(sum(s.total), 0)
        }
    )
  end

  @doc "Per-store breakdown (completed sales) for the date range: store, transactions, revenue."
  def sales_by_store(%Scope{} = scope, %Date{} = date_from, %Date{} = date_to) do
    Repo.all(
      from s in completed_sales(scope, date_from, date_to),
        join: st in assoc(s, :store),
        group_by: [st.id, st.name],
        order_by: [desc: sum(s.total)],
        select: %{
          store: st.name,
          transactions: count(s.id),
          revenue: coalesce(sum(s.total), 0)
        }
    )
  end

  ## Helpers

  defp to_decimal(nil), do: Decimal.new(0)
  defp to_decimal(%Decimal{} = d), do: d
  defp to_decimal(n) when is_integer(n), do: Decimal.new(n)
  defp to_decimal(n) when is_float(n), do: Decimal.from_float(n)

  # Anything that isn't a finite number ("abc", "NaN", "Infinity") counts as 0.
  defp to_decimal(s) when is_binary(s) do
    case s |> String.trim() |> Decimal.parse() do
      {%Decimal{coef: coef} = d, _} when is_integer(coef) -> d
      _ -> Decimal.new(0)
    end
  end
end
