defmodule ZahlungsWeb.CashierLive do
  @moduledoc """
  Cashier / point-of-sale screen: search products, build a cart, take payment,
  and complete a transaction (which records the sale and decrements stock).
  """
  use ZahlungsWeb, :live_view

  alias Zahlungs.{
    Catalog,
    Customers,
    HeldCarts,
    LocalTime,
    MenuOptions,
    Organizations,
    Promotions,
    Sales,
    Shifts
  }

  alias Zahlungs.TableOrders
  alias ZahlungsWeb.{AmountInput, TransferRefusal}
  alias ZahlungsWeb.CashierLive.{Cart, CartBackup, OptionPicker}

  @transfer_refusals TransferRefusal.reasons()

  @impl true
  def mount(params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "Cashier", last_sale: nil, last_sale_balance: nil, scanning: false)
     |> assign(:confirming_sale, false)
     # Until the tablet has said what it kept (restore_cart), nothing is sent to
     # it: this empty cart would replace the copy.
     |> assign(cart_synced: false, cart_copy: nil)
     |> assign(credit_query: "", credit_results: [])
     |> assign(:discount_limit, discount_limit(socket.assigns.current_user))
     |> load_methods()
     |> assign(
       receivable_open: false,
       receivable_query: "",
       receivable_results: [],
       receivable_customer: nil,
       receivable_balance: nil,
       receivable_notes: [],
       last_payment: nil,
       repayment_method: "cash",
       repayment_account_id: nil
     )
     |> assign(category_id: nil, cart_open: false, held_open: false, held: [])
     |> assign(:category_options, Zahlungs.Catalog.category_options())
     |> assign(opening_cash: "", closing: false, close_note: "", summary: nil)
     |> assign(counted_cash: "", counted_unclear: nil)
     |> assign(:closed_shift_id, nil)
     |> assign(:services_processing, 0)
     |> assign(
       movement_open: false,
       mv_category: "expense",
       mv_amount: "",
       mv_note: "",
       mv_supplier_id: "",
       movements: [],
       supplier_options: Zahlungs.Catalog.supplier_options()
     )
     |> assign_shift(Shifts.current_shift(socket.assigns.current_user))
     |> load_movements()
     |> load_held_count()
     |> subscribe_held()
     |> assign(table_orders: [], table_orders_open: false, table_order: nil)
     |> load_table_orders()
     |> subscribe_table_orders()
     |> open_table_orders(params)
     |> reset_cart()}
  end

  # `?pesanan=1` (from Home) opens the table orders panel; only where there is one.
  defp open_table_orders(
         %{assigns: %{shift: %Shifts.Shift{}, business_type: "coffee"}} = socket,
         %{"pesanan" => "1"}
       ),
       do: assign(socket, :table_orders_open, true)

  defp open_table_orders(socket, _params), do: socket

  # The payment methods the organization takes, as {value, label}. Piutang's
  # panel also stays for an organization with customers: what they owe is
  # still repaid once credit is off.
  defp load_methods(socket) do
    on = Organizations.payment_methods(socket.assigns.current_user.organization_id)

    socket
    |> assign(
      methods:
        Enum.filter(Organizations.all_payment_methods(), fn {method, _} -> method in on end),
      receivables?: "credit" in on or Customers.any?()
    )
    |> load_transfer_accounts()
    |> drop_method_if_off(on)
  end

  # The accounts a transfer can go to. The chosen one stays while it is still
  # active; a lone account is chosen by itself.
  defp load_transfer_accounts(socket) do
    accounts = Zahlungs.TransferAccounts.list(active_only: true)
    chosen = socket.assigns[:transfer_account_id]

    chosen =
      cond do
        Enum.any?(accounts, &(&1.id == chosen)) -> chosen
        match?([_], accounts) -> hd(accounts).id
        true -> nil
      end

    assign(socket, transfer_accounts: accounts, transfer_account_id: chosen)
  end

  defp transfer_account(%{transfer_accounts: accounts, transfer_account_id: id}),
    do: Enum.find(accounts, &(&1.id == id))

  # The cart's method goes back to cash once it is off.
  defp drop_method_if_off(%{assigns: %{payment_method: method}} = socket, on)
       when method != "cash" do
    if method in on,
      do: socket,
      else: socket |> assign(:payment_method, "cash") |> assign_totals()
  end

  defp drop_method_if_off(socket, _on), do: socket

  # Held carts come and go on the other tablets of the shift's store.
  @impl true
  def handle_info({:held_carts_changed, _store_id}, socket) do
    socket = load_held_count(socket)
    {:noreply, if(socket.assigns.held_open, do: load_held(socket), else: socket)}
  end

  # Orders customers send from their table's QR (coffee stores): a beep when a
  # new one arrives.
  def handle_info({:table_orders_changed, _store_id}, socket) do
    waiting = new_table_orders(socket.assigns.table_orders)
    socket = load_table_orders(socket)

    {:noreply,
     if(new_table_orders(socket.assigns.table_orders) > waiting,
       do: push_event(socket, "beep", %{type: "ok"}),
       else: socket
     )}
  end

  defp subscribe_held(%{assigns: %{shift: %Shifts.Shift{store_id: store_id}}} = socket) do
    if connected?(socket), do: HeldCarts.subscribe(store_id)
    socket
  end

  defp subscribe_held(socket), do: socket

  defp subscribe_table_orders(
         %{assigns: %{shift: %Shifts.Shift{store_id: store_id}, business_type: "coffee"}} = socket
       ) do
    if connected?(socket), do: TableOrders.subscribe(store_id)
    socket
  end

  defp subscribe_table_orders(socket), do: socket

  defp load_table_orders(%{assigns: %{shift: %Shifts.Shift{}, business_type: "coffee"}} = socket),
    do: assign(socket, :table_orders, TableOrders.list_open(socket.assigns.current_user))

  defp load_table_orders(socket), do: assign(socket, :table_orders, [])

  defp new_table_orders(orders), do: Enum.count(orders, &(&1.status == "new"))

  # The order in the cart goes back to the queue (Kembalikan, an emptied cart).
  defp release_table_order(%{assigns: %{table_order: %{id: id}}} = socket) do
    TableOrders.release(socket.assigns.current_user, id)
    socket |> assign(:table_order, nil) |> load_table_orders()
  end

  defp release_table_order(socket), do: socket

  # What is rung up next is another cart, also for the recorded sales' keys.
  defp release_if_empty(%{assigns: %{cart: []}} = socket),
    do: socket |> assign(:cart_key, Ecto.UUID.generate()) |> release_table_order()

  defp release_if_empty(socket), do: socket

  # What the sale is told about the money, the account and the table order.
  defp checkout_payment(assigns) do
    payment = %{
      amount_paid: assigns.amount_paid,
      discount: assigns.discount,
      tax: assigns.tax,
      payment_method: assigns.payment_method,
      transfer_account_id: assigns.transfer_account_id,
      transfer_expected: shown_label(transfer_account(assigns)),
      expected_total: assigns.total,
      table_order_id: table_order_id(assigns.table_order),
      client_ref: assigns.cart_key
    }

    if assigns.payment_method == "credit",
      do:
        Map.merge(payment, %{
          amount_paid: assigns.down_payment,
          customer_id: assigns.credit_customer && assigns.credit_customer.id,
          due_date: assigns.due_date
        }),
      else: payment
  end

  defp table_order_id(nil), do: nil
  defp table_order_id(order), do: order.id

  # Sales are recorded in the store of the open shift, so that is the store
  # whose stock and clock this screen shows — for an admin it can differ from
  # the store picked in the navbar after the shift was opened.
  defp assign_shift(socket, shift) do
    scope = socket.assigns.current_scope

    sale_scope =
      if shift && (is_nil(scope.store) or shift.store_id != scope.store.id),
        do: %{scope | store: Zahlungs.Stores.get_store!(shift.store_id)},
        else: scope

    assign(socket,
      shift: shift,
      sale_scope: sale_scope,
      business_type: business_type(shift, sale_scope),
      promotions: promotions(shift, sale_scope)
    )
  end

  # The promotions running today in the shift's store, applied to the cart as
  # it changes; the sale works them out again when it is recorded.
  defp reload_promotions(socket),
    do: assign(socket, :promotions, promotions(socket.assigns.shift, socket.assigns.sale_scope))

  # The cart's prices and options as the catalog has them now, with what was
  # dropped from it (see Cart.refresh/3).
  defp refresh_cart(socket) do
    cart = socket.assigns.cart

    products =
      Catalog.list_products(socket.assigns.sale_scope, ids: Enum.map(cart, & &1.product_id))

    {cart, dropped} = Cart.refresh(cart, Map.new(products, &{&1.id, &1}), option_groups(products))
    {socket |> assign(:cart, cart) |> assign_totals(), dropped}
  end

  # The option groups of the menu items among `products`, by product id.
  defp option_groups(products),
    do: MenuOptions.groups_for(for %{kind: "menu"} = product <- products, do: product.id)

  # Before the money is taken: menu items may have lost an option, or got
  # another price, since they were added. `{:changed, message}` when the cart
  # isn't what the cashier has seen.
  defp recheck_options(socket) do
    if Enum.any?(socket.assigns.cart, &(&1.kind == "menu")) do
      seen = seen(socket.assigns.cart)
      {socket, dropped} = refresh_cart(socket)

      cond do
        dropped != [] -> {{:changed, dropped_message(dropped) <> " Periksa lagi."}, socket}
        Cart.incomplete(socket.assigns.cart) -> {:same, socket}
        seen(socket.assigns.cart) != seen -> {{:changed, error_message(:prices_changed)}, socket}
        true -> {:same, socket}
      end
    else
      {:same, socket}
    end
  end

  defp seen(cart), do: Enum.map(cart, &{&1.id, Decimal.normalize(&1.unit_price)})

  defp dropped_message(dropped) do
    Enum.map_join(dropped, " ", fn {name, options} ->
      "#{name}: #{Enum.join(options, ", ")} sudah tidak ada."
    end)
  end

  defp incomplete_message(line),
    do: "Lengkapi pilihan #{line.name}: #{Enum.join(line.missing, ", ")}."

  # "coffee" shows menu items and hides the camera. The open shift's store
  # decides, and the sale checks it again.
  defp business_type(nil, _sale_scope), do: "retail"
  defp business_type(_shift, sale_scope), do: Zahlungs.Stores.business_type(sale_scope.store)

  defp promotions(nil, _sale_scope), do: []

  defp promotions(_shift, sale_scope) do
    store = sale_scope.store
    Promotions.active_for(store, LocalTime.today(store))
  end

  # An organization may limit a cashier's manual discount; admins aren't limited.
  defp discount_limit(%{role: "admin"}), do: nil
  defp discount_limit(user), do: Promotions.cashier_discount_limit(user.organization_id)

  # Re-reads the user's open shift: the one in assigns can be stale when it was
  # closed (or a new one opened) from another tab or device.
  defp refresh_shift(socket) do
    socket
    |> assign_shift(Shifts.current_shift(socket.assigns.current_user))
    |> load_movements()
    |> load_products()
    |> load_held_count()
    |> drop_stale_table_order()
  end

  # A table order belongs to the shift that took it: once that shift is gone
  # (closed here or elsewhere) the order was freed or cancelled, so the cart
  # holding it is emptied.
  defp drop_stale_table_order(%{assigns: %{table_order: %{taken_shift_id: shift_id}}} = socket) do
    socket =
      case socket.assigns.shift do
        %Shifts.Shift{id: ^shift_id} -> socket
        _ -> socket |> reset_cart() |> push_event("reset_amount_paid", %{})
      end

    socket |> assign(:table_orders_open, false) |> load_table_orders()
  end

  defp drop_stale_table_order(socket),
    do: socket |> assign(:table_orders_open, false) |> load_table_orders()

  @tile_limit 24

  # The product tiles: what can be sold right now in the open shift's store,
  # narrowed by the search box and the category chip. Empty without a shift.
  defp load_products(socket) do
    results =
      if socket.assigns.shift do
        Catalog.list_products(
          socket.assigns.sale_scope,
          [
            search: socket.assigns.search,
            category_id: socket.assigns.category_id,
            active: true,
            limit: @tile_limit
          ] ++ tile_filter(socket.assigns.business_type)
        )
      else
        []
      end

    # Which tiles ask something; what they ask is read when the popup opens.
    asking = results |> option_groups() |> Map.keys() |> MapSet.new()
    assign(socket, results: results, asking: asking)
  end

  # A shop lists goods in stock; a coffee shop its menu and its goods, the
  # sold-out ones too (shown "Habis", after the rest).
  defp tile_filter("coffee"), do: [sold_out_last: true]
  defp tile_filter(_retail), do: [kind: "goods", in_stock: true]

  # What this screen can't sell: goods with nothing left, a menu item in a shop.
  defp unsellable(%{kind: "menu"}, "retail"), do: "Produk ini hanya dijual di kedai."

  defp unsellable(%{kind: "goods", stock: stock}, _type) when stock <= 0,
    do: "Product is out of stock."

  defp unsellable(_product, _type), do: nil

  # Closing is final: a count left blank is refused, not taken as an empty drawer.
  defp close_shift(_shift, "", _note), do: {:error, :blank_count}
  defp close_shift(shift, counted, note), do: Shifts.close_shift(shift, counted, note)

  # How many carts are held in the open shift's store (Tunda).
  defp load_held_count(socket) do
    assign(socket, :held_count, HeldCarts.count(socket.assigns.current_user))
  end

  defp load_held(socket) do
    socket
    |> assign(:held, HeldCarts.list(socket.assigns.current_user))
    |> load_held_count()
  end

  defp load_movements(socket) do
    movements =
      if socket.assigns.shift, do: Shifts.list_cash_movements(socket.assigns.shift), else: []

    assign(socket, :movements, movements)
  end

  @impl true
  def handle_event("open_shift", %{"opening_cash" => opening_cash}, socket) do
    with {:ok, cash} <- AmountInput.strict(opening_cash),
         {:ok, shift} <- Shifts.open_shift(socket.assigns.current_scope, cash) do
      {:noreply,
       socket
       |> assign_shift(shift)
       |> assign(:closed_shift_id, nil)
       |> load_movements()
       |> load_products()
       |> load_held_count()
       |> subscribe_held()
       |> load_table_orders()
       |> subscribe_table_orders()
       |> put_flash(:info, "Shift opened.")}
    else
      {:error, message} when is_binary(message) ->
        {:noreply, put_flash(socket, :error, "Modal awal: #{message}.")}

      {:error, :already_open} ->
        {:noreply,
         socket
         |> assign_shift(Shifts.current_shift(socket.assigns.current_user))
         |> put_flash(:error, "You already have an open shift.")}

      {:error, :no_store} ->
        {:noreply,
         put_flash(socket, :error, "Pilih satu toko di menu atas dulu untuk membuka shift.")}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, "Could not open shift (check the opening cash).")}
    end
  end

  def handle_event("toggle_close", _params, socket) do
    {:noreply,
     socket
     |> assign(:closing, not socket.assigns.closing)
     |> assign(:summary, socket.assigns.shift && Shifts.shift_summary(socket.assigns.shift))
     |> assign(counted_cash: "", counted_unclear: nil, close_note: "")}
  end

  def handle_event("close_change", params, socket) do
    typed = params["counted_cash"] || ""

    # Text that isn't clearly an amount stays as typed, with what is wrong.
    {counted, unclear} =
      case AmountInput.strict(typed) do
        {:ok, counted} -> {counted, nil}
        {:error, message} -> {"", %{typed: typed, message: message}}
      end

    {:noreply,
     assign(socket,
       counted_cash: counted,
       counted_unclear: unclear,
       close_note: params["note"] || ""
     )}
  end

  def handle_event("close_shift", %{"counted_cash" => counted, "note" => note}, socket) do
    with {:ok, counted} <- AmountInput.strict(counted),
         {:ok, closed} <- close_shift(socket.assigns.shift, counted, note) do
      {:noreply,
       socket
       |> assign(closing: false, movements: [], closed_shift_id: closed.id)
       |> assign_shift(nil)
       |> drop_stale_table_order()
       |> put_flash(:info, "Shift closed. Variance: #{format_price(closed.variance)}.")}
    else
      {:error, message} when is_binary(message) ->
        {:noreply, put_flash(socket, :error, "Uang di laci: #{message}.")}

      {:error, :not_open} ->
        {:noreply,
         socket
         |> assign(closing: false)
         |> refresh_shift()
         |> put_flash(:error, "Shift ini sudah ditutup.")}

      {:error, :services_processing} ->
        count = Zahlungs.Services.count_blocking_close(socket.assigns.shift)

        {:noreply,
         socket
         |> assign(:services_processing, count)
         |> put_flash(:error, "Selesaikan dulu #{count} layanan yang masih diproses.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Could not close the shift.")}
    end
  end

  def handle_event("toggle_movement", _params, socket) do
    {:noreply,
     socket
     |> assign(:movement_open, not socket.assigns.movement_open)
     |> assign(mv_category: "expense", mv_amount: "", mv_note: "", mv_supplier_id: "")}
  end

  def handle_event("movement_change", params, socket) do
    {:noreply,
     assign(socket,
       mv_category: params["category"] || socket.assigns.mv_category,
       mv_amount: params["amount"] || "",
       mv_note: params["note"] || "",
       mv_supplier_id: params["supplier_id"] || ""
     )}
  end

  def handle_event("save_movement", params, socket) do
    attrs = %{
      "category" => params["category"],
      "note" => params["note"],
      "supplier_id" => blank_to_nil(params["supplier_id"])
    }

    with {:ok, amount} <- AmountInput.strict(params["amount"]),
         {:ok, _movement} <-
           Shifts.add_cash_movement(socket.assigns.shift, Map.put(attrs, "amount", amount)) do
      {:noreply,
       socket
       |> assign(movement_open: false)
       |> load_movements()
       |> put_flash(:info, "Gerakan kas dicatat.")}
    else
      {:error, message} when is_binary(message) ->
        {:noreply, put_flash(socket, :error, "Jumlah: #{message}.")}

      {:error, %Ecto.Changeset{}} ->
        {:noreply, put_flash(socket, :error, "Gagal mencatat (cek jumlah & supplier).")}

      {:error, :not_open} ->
        {:noreply,
         socket
         |> assign(movement_open: false)
         |> refresh_shift()
         |> put_flash(:error, "Shift ini sudah ditutup.")}
    end
  end

  @impl true
  def handle_event("search", %{"q" => q}, socket) do
    {:noreply, socket |> assign(:search, q) |> load_products()}
  end

  def handle_event("set_category", %{"id" => id}, socket) do
    category_id = if id in [nil, ""], do: nil, else: to_int(id)
    {:noreply, socket |> assign(:category_id, category_id) |> load_products()}
  end

  # Portrait tablets show the cart as a panel over the product tiles.
  def handle_event("toggle_cart", _params, socket) do
    {:noreply, assign(socket, :cart_open, not socket.assigns.cart_open)}
  end

  # One tap instead of typing the cash handed over: the exact total (rounded up
  # to whole rupiah) or a banknote amount. The input is owned by a JS hook, so
  # the new value is pushed to it as well.
  def handle_event("quick_cash", %{"amount" => amount}, socket) do
    value =
      case amount do
        "exact" ->
          socket.assigns.total |> Decimal.round(0, :ceiling) |> Decimal.to_integer()

        other ->
          to_int(other)
      end
      |> Integer.to_string()

    {:noreply,
     socket
     |> assign(:amount_paid, value)
     |> assign_totals()
     |> push_event("set_amount_paid_input", %{value: value})}
  end

  # Submit (Enter) — also fired by a barcode scanner after it "types" the code.
  # An exact barcode/SKU match is added to the cart and the box is cleared so the
  # next item can be scanned immediately.
  def handle_event("scan", %{"q" => code}, socket) do
    case Catalog.get_product_by_code(socket.assigns.sale_scope, code) do
      nil ->
        {:noreply,
         socket
         |> assign(search: code)
         |> push_event("beep", %{type: "error"})
         |> put_flash(:error, "No product found for \"#{String.trim(code)}\".")}

      product ->
        case unsellable(product, socket.assigns.business_type) do
          nil ->
            socket = socket |> choose(product, option_groups([product])) |> assign(:search, "")

            {:noreply,
             socket
             |> load_products()
             |> assign_totals()
             |> push_event("beep", %{type: "ok"})
             |> then(
               &if(&1.assigns.picker,
                 do: &1,
                 else: put_flash(&1, :info, "Added #{product.name}.")
               )
             )}

          message ->
            {:noreply,
             socket
             |> push_event("beep", %{type: "error"})
             |> put_flash(:error, message)}
        end
    end
  end

  def handle_event("toggle_camera", _params, socket) do
    {:noreply, assign(socket, :scanning, not socket.assigns.scanning)}
  end

  def handle_event("camera_unsupported", _params, socket) do
    {:noreply,
     socket
     |> assign(:scanning, false)
     |> put_flash(
       :error,
       "Camera scanning isn't supported on this browser. Use a USB scanner or type the code."
     )}
  end

  def handle_event("camera_error", %{"message" => message}, socket) do
    {:noreply,
     socket
     |> assign(:scanning, false)
     |> put_flash(:error, "Could not start the camera: #{message}")}
  end

  def handle_event("add", %{"id" => id}, socket) do
    id = to_int(id)
    product = Enum.find(socket.assigns.results, &(&1.id == id))

    socket =
      if product && is_nil(unsellable(product, socket.assigns.business_type)),
        do: socket |> tapped(product) |> push_event("beep", %{type: "ok"}),
        else: socket

    {:noreply, assign_totals(socket)}
  end

  def handle_event("inc", %{"id" => id}, socket) do
    item = Cart.find(socket.assigns.cart, id)
    socket = if item, do: update_qty(socket, id, item.quantity + 1), else: socket
    {:noreply, assign_totals(socket)}
  end

  def handle_event("dec", %{"id" => id}, socket) do
    item = Cart.find(socket.assigns.cart, id)

    socket =
      cond do
        is_nil(item) -> socket
        item.quantity <= 1 -> remove_item(socket, id)
        true -> update_qty(socket, id, item.quantity - 1)
      end

    {:noreply, socket |> release_if_empty() |> assign_totals()}
  end

  def handle_event("remove", %{"id" => id}, socket) do
    {:noreply, socket |> remove_item(id) |> release_if_empty() |> assign_totals()}
  end

  # Ubah: a menu item's options and note, asked again.
  def handle_event("edit_line", %{"id" => id}, socket) do
    case Cart.find(socket.assigns.cart, id) do
      %{kind: "menu"} = line -> {:noreply, edit_line(socket, line)}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("pick_cancel", _params, socket), do: {:noreply, assign(socket, :picker, nil)}

  # Nothing is being asked (any more): a second click on the way.
  def handle_event("pick_" <> _, _params, %{assigns: %{picker: nil}} = socket),
    do: {:noreply, socket}

  def handle_event("pick_change", params, socket),
    do: {:noreply, update(socket, :picker, &OptionPicker.typed(&1, params))}

  # The answer goes into the cart only as the database has it now.
  def handle_event("pick_submit", params, socket) do
    picker = OptionPicker.typed(socket.assigns.picker, params)

    case menu_product(socket, picker.product.id) do
      nil ->
        {:noreply, socket |> assign(:picker, nil) |> off_the_menu(picker.product)}

      product ->
        groups = option_groups([product])[product.id] || []
        {:noreply, picked(socket, %{picker | product: product, groups: groups})}
    end
  end

  def handle_event("toggle_table_orders", _params, socket) do
    {:noreply,
     socket
     |> assign(:table_orders_open, not socket.assigns.table_orders_open)
     |> load_table_orders()}
  end

  # Ambil: the order's items into an empty cart, at today's prices.
  def handle_event("take_table_order", _params, %{assigns: %{cart: [_ | _]}} = socket),
    do: {:noreply, put_flash(socket, :error, "Kosongkan atau tunda keranjang dulu.")}

  def handle_event("take_table_order", %{"id" => id}, socket) do
    case TableOrders.take(socket.assigns.current_user, id) do
      {:ok, order} ->
        {:noreply, socket |> fill_table_order(order) |> load_table_orders()}

      {:error, :no_open_shift} ->
        {:noreply, socket |> refresh_shift() |> put_flash(:error, error_message(:no_open_shift))}

      {:error, :not_available} ->
        {:noreply,
         socket
         |> load_table_orders()
         |> put_flash(:error, "Pesanan ini sudah diambil kasir lain.")}
    end
  end

  def handle_event("release_table_order", _params, socket) do
    {:noreply,
     socket
     |> release_table_order()
     |> reset_cart()
     |> push_event("reset_amount_paid", %{})}
  end

  def handle_event("reject_table_order", %{"id" => id}, socket) do
    case TableOrders.reject(socket.assigns.current_user, id) do
      :ok ->
        {:noreply, load_table_orders(socket)}

      {:error, :not_available} ->
        {:noreply,
         socket
         |> load_table_orders()
         |> put_flash(:error, "Pesanan ini sudah diambil kasir lain.")}
    end
  end

  def handle_event("set_amount_paid", %{"value" => value}, socket) do
    {:noreply, socket |> assign(:amount_paid, value) |> assign_totals()}
  end

  def handle_event("set_transfer_account", %{"id" => id}, socket) do
    id = if is_binary(id), do: parse_id(id), else: id

    if Enum.any?(socket.assigns.transfer_accounts, &(&1.id == id)),
      do: {:noreply, socket |> assign(:transfer_account_id, id) |> assign_totals()},
      else: {:noreply, socket}
  end

  def handle_event("set_payment_method", %{"method" => method}, socket) do
    if List.keymember?(socket.assigns.methods, method, 0),
      do: {:noreply, socket |> assign(:payment_method, method) |> assign_totals()},
      else: {:noreply, socket}
  end

  # Piutang: the customer who owes the rest of this sale.
  def handle_event("credit_search", %{"q" => q}, socket) do
    {:noreply,
     assign(socket, credit_query: q, credit_results: find_customers(q, active_only: true))}
  end

  def handle_event("credit_pick", %{"id" => id}, socket) do
    {:noreply, socket |> pick_credit_customer(Customers.get_customer!(id)) |> assign_totals()}
  end

  def handle_event("credit_new", params, socket) do
    attrs = %{"name" => params["name"] || "", "phone" => params["phone"]}

    case Customers.create_customer(socket.assigns.current_user, attrs) do
      {:ok, customer} ->
        {:noreply,
         socket
         |> pick_credit_customer(customer)
         |> assign_totals()
         |> put_flash(:info, "Pelanggan ditambahkan. Limit piutang diatur admin.")}

      {:error, _changeset} ->
        {:noreply, put_flash(socket, :error, "Nama kosong atau sudah dipakai pelanggan lain.")}
    end
  end

  def handle_event("credit_clear", _params, socket) do
    {:noreply, socket |> assign(credit_customer: nil, credit_available: nil) |> assign_totals()}
  end

  def handle_event("credit_fields", params, socket) do
    {:noreply,
     socket
     |> assign(
       down_payment: strip_money(params["down_payment"] || ""),
       due_date: params["due_date"] || socket.assigns.due_date
     )
     |> assign_totals()}
  end

  # Piutang: repayments, taken on this shift whatever store the debt is from.
  def handle_event("toggle_receivable", _params, socket) do
    {:noreply,
     assign(socket,
       receivable_open: not socket.assigns.receivable_open,
       receivable_query: "",
       receivable_results: [],
       receivable_customer: nil,
       last_payment: nil
     )}
  end

  def handle_event("receivable_search", %{"q" => q}, socket) do
    {:noreply, assign(socket, receivable_query: q, receivable_results: find_customers(q, []))}
  end

  def handle_event("receivable_pick", %{"id" => id}, socket) do
    {:noreply,
     socket
     |> assign(receivable_results: [], last_payment: nil)
     |> load_receivable(Customers.get_customer!(id))}
  end

  def handle_event("repayment_change", params, socket) do
    {:noreply,
     assign(socket,
       repayment_method: params["payment_method"] || "cash",
       repayment_account_id: params["transfer_account_id"]
     )}
  end

  def handle_event("receive_payment", params, socket) do
    customer = socket.assigns.receivable_customer

    attrs =
      Map.take(params, ["payment_method", "transfer_account_id", "transfer_expected", "note"])

    with {:ok, amount} <- AmountInput.strict(params["amount"]),
         attrs = Map.put(attrs, "amount", amount),
         {:ok, payment} <-
           Customers.receive_payment(socket.assigns.current_user, customer.id, attrs) do
      {:noreply,
       socket
       |> assign(:last_payment, payment)
       |> load_receivable(customer)
       |> put_flash(:info, "Pelunasan #{format_price(payment.amount)} diterima.")}
    else
      {:error, message} when is_binary(message) ->
        {:noreply, put_flash(socket, :error, "Jumlah: #{message}.")}

      {:error, :no_open_shift} ->
        {:noreply, socket |> refresh_shift() |> put_flash(:error, error_message(:no_open_shift))}

      {:error, %Ecto.Changeset{}} ->
        {:noreply, put_flash(socket, :error, "Isi jumlah dan cara bayar yang benar.")}

      {:error, reason}
      when reason in [
             :payment_method_off,
             :transfer_account_off,
             :transfer_account_required,
             :transfer_account_changed
           ] ->
        {:noreply, socket |> load_methods() |> refused(reason)}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  # The cart form sends only discount and tax; the amount paid is a field of its
  # own ("set_amount_paid"), so what was typed there stays.
  def handle_event("payment", params, socket) do
    {:noreply,
     socket
     |> assign(
       discount: AmountInput.typed(params["discount"]),
       tax: AmountInput.typed(params["tax"]),
       amount_paid: params["amount_paid"] || socket.assigns.amount_paid
     )
     |> assign_totals()}
  end

  # Completing a sale is two steps: the popup says what is about to be sold, and
  # only its confirmation records it.
  # The accounts are read again first: the popup reads out the number the
  # customer pays to, so it must be the one in the database now.
  def handle_event("review_checkout", _params, socket) do
    socket =
      if socket.assigns.payment_method == "transfer",
        do: socket |> load_transfer_accounts() |> assign_totals(),
        else: socket

    case recheck_options(socket) do
      {{:changed, message}, socket} ->
        {:noreply, put_flash(socket, :error, message)}

      {:same, %{assigns: %{can_checkout: true}} = socket} ->
        {:noreply, assign(socket, :confirming_sale, true)}

      {:same, socket} ->
        {:noreply, put_flash(socket, :error, checkout_problem(socket.assigns))}
    end
  end

  def handle_event("cancel_checkout", _params, socket),
    do: {:noreply, assign(socket, :confirming_sale, false)}

  # Not confirming (any more): a second click on the way, or a stale screen.
  def handle_event("confirm_checkout", _params, %{assigns: %{confirming_sale: false}} = socket),
    do: {:noreply, socket}

  def handle_event("confirm_checkout", _params, socket) do
    socket = assign(socket, :confirming_sale, false)
    cart = Cart.for_sale(socket.assigns.cart)

    case Sales.create_sale(socket.assigns.current_user, cart, checkout_payment(socket.assigns)) do
      {:ok, sale} ->
        {:noreply, socket |> show_sale(sale) |> put_flash(:info, "Sale #{sale.code} completed.")}

      # The first click was recorded, its answer never reached the tablet.
      {:error, {:already_recorded, sale}} ->
        {:noreply, already_recorded(socket, cart, sale)}

      # The shift was closed elsewhere (e.g. another tab): show the real state.
      {:error, :no_open_shift} ->
        {:noreply, socket |> refresh_shift() |> put_flash(:error, error_message(:no_open_shift))}

      # The table order is no longer this cashier's (paid or taken elsewhere).
      {:error, :table_order_unavailable} ->
        {:noreply,
         socket
         |> reset_cart()
         |> push_event("reset_amount_paid", %{})
         |> load_table_orders()
         |> put_flash(:error, "Pesanan meja ini sudah diproses di kasir lain.")}

      # An admin turned the method or the account off meanwhile: the choices
      # are read again, the cart stays.
      {:error, reason}
      when reason in [
             :payment_method_off,
             :transfer_account_off,
             :transfer_account_required,
             :transfer_account_changed
           ] ->
        {:noreply,
         socket
         |> load_methods()
         |> assign_totals()
         |> refused(reason)}

      # A promotion or a price changed since the screen was priced: show the
      # new total before taking the money.
      {:error, :prices_changed} ->
        {:noreply, socket |> reprice() |> put_flash(:error, error_message(:prices_changed))}

      # An option was sold out or deleted, or a group changed, since.
      {:error, {:options_changed, _name} = reason} ->
        {:noreply, socket |> put_flash(:error, error_message(reason)) |> reprice()}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  # The tablet's copy of the cart, sent by a new screen once: after a reload or
  # a lost connection. Nil when it keeps none. The field of the amount paid is
  # the hook's own and may show something else than this new screen has.
  def handle_event("restore_cart", %{"cart" => copy}, socket) do
    socket = socket |> assign(:cart_synced, true) |> restore_cart(copy)

    {:noreply, push_event(socket, "set_amount_paid_input", %{value: socket.assigns.amount_paid})}
  end

  # Tunda: put the cart aside in the shift's store, empty the screen.
  def handle_event("hold", _params, %{assigns: %{cart: []}} = socket), do: {:noreply, socket}

  def handle_event("hold", _params, %{assigns: %{table_order: %{}}} = socket),
    do: {:noreply, put_flash(socket, :error, "Kembalikan pesanan meja ke antrean dulu.")}

  def handle_event("hold", params, socket) do
    case hold_cart(socket, params["note"]) do
      {:ok, _held} ->
        {:noreply,
         socket
         |> reset_cart()
         |> push_event("reset_amount_paid", %{})
         |> load_held()
         |> put_flash(:info, "Keranjang ditunda.")}

      {:error, %Ecto.Changeset{}} ->
        {:noreply, put_flash(socket, :error, "Catatan paling banyak 60 karakter.")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("toggle_held", _params, socket) do
    socket = assign(socket, :held_open, not socket.assigns.held_open)
    {:noreply, if(socket.assigns.held_open, do: load_held(socket), else: socket)}
  end

  # Lanjutkan: a cart on the screen is held first, so nothing is lost.
  def handle_event("resume_held", _params, %{assigns: %{table_order: %{}}} = socket),
    do: {:noreply, put_flash(socket, :error, "Kembalikan pesanan meja ke antrean dulu.")}

  def handle_event("resume_held", %{"id" => id}, socket) do
    case HeldCarts.resume(socket.assigns.current_user, id, screen_cart(socket)) do
      {:ok, resumed} ->
        {:noreply,
         socket
         |> reset_cart()
         |> fill_cart(resumed)
         |> assign(:held_open, false)
         |> assign_totals()
         |> push_event("reset_amount_paid", %{})
         |> load_held()
         |> resumed_flash(resumed)}

      {:error, :not_found} ->
        {:noreply,
         socket
         |> load_held()
         |> put_flash(:error, "Sudah dilanjutkan atau dihapus di kasir lain.")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("delete_held", %{"id" => id}, socket) do
    case HeldCarts.delete(socket.assigns.current_user, id) do
      :ok ->
        {:noreply, load_held(socket)}

      {:error, :not_found} ->
        {:noreply,
         socket
         |> load_held()
         |> put_flash(:error, "Sudah dilanjutkan atau dihapus di kasir lain.")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("new_sale", _params, socket) do
    {:noreply,
     socket
     |> release_table_order()
     |> assign(:last_sale, nil)
     |> reset_cart()
     |> push_event("reset_amount_paid", %{})}
  end

  ## Cart helpers

  # The receipt of a recorded cart, and an empty one for the next customer.
  defp show_sale(socket, sale) do
    socket
    |> assign(:last_sale, sale)
    |> assign(:last_sale_balance, sale.customer_id && Customers.balance(sale.customer_id))
    |> reset_cart()
    |> push_event("reset_amount_paid", %{})
  end

  # The tablet's copy follows every change of the cart (see CartBackup).
  defp save_cart(%{assigns: %{cart_synced: true}} = socket) do
    case CartBackup.snapshot(socket.assigns) do
      copy when copy == socket.assigns.cart_copy -> socket
      copy -> socket |> assign(:cart_copy, copy) |> push_event("cart_saved", copy)
    end
  end

  defp save_cart(socket), do: socket

  # A screen that stayed connected, or one already filled again, keeps its cart.
  # Without a shift there is nothing to restore into.
  defp restore_cart(%{assigns: %{shift: %Shifts.Shift{} = shift, cart: []}} = socket, copy)
       when copy != nil do
    user_id = socket.assigns.current_user.id

    case CartBackup.parse(copy) do
      :error ->
        save_cart(socket)

      {:ok, %{user_id: ^user_id} = copy} ->
        key = cart_key(copy.key)
        sale = Sales.get_sale_by_client_ref(socket.assigns.sale_scope, key)
        restore_copy(socket, %{copy | key: key}, sale, copy.shift_id == shift.id)

      {:ok, _another_cashiers} ->
        socket
    end
  end

  defp restore_cart(socket, _copy), do: socket

  # A copy of this cashier's, with the sale its key has (nil: not sold), and
  # whether it is of the open shift.
  defp restore_copy(socket, copy, sale, this_shift?) do
    cond do
      sale && Cart.sold_as?(copy.items, sale) ->
        show_recorded(socket, sale, "sudah tercatat")

      not this_shift? ->
        save_cart(socket)

      sale ->
        socket = load_table_orders(socket)
        order = still_taken(socket, copy.table_order_id)

        socket
        |> refill_cart(%{copy | table_order_id: order && order.id})
        |> keep_other_cart(sale)

      true ->
        refill_cart(socket, copy)
    end
  end

  defp already_recorded(socket, lines, sale) do
    if Cart.sold_as?(lines, sale),
      do: show_recorded(socket, sale, "sudah tercatat sebelumnya"),
      else: keep_other_cart(socket, sale)
  end

  defp show_recorded(socket, sale, words) do
    socket
    |> show_sale(sale)
    |> put_flash(:info, "Penjualan #{sale.code} #{words}. Jangan terima pembayaran lagi.")
  end

  defp cart_key(key) do
    case Ecto.UUID.cast(key) do
      {:ok, key} -> key
      :error -> Ecto.UUID.generate()
    end
  end

  # The key was sold with other contents: two screens held one cart, or it was
  # changed while the first click was still on its way. What is on this screen
  # wasn't sold, so it stays, as a cart of its own; only the cashier knows
  # whether the customer still has to pay for it.
  defp keep_other_cart(socket, sale) do
    socket = load_table_orders(socket)
    order = socket.assigns.table_order

    socket
    |> assign(
      cart_key: Ecto.UUID.generate(),
      table_order: still_taken(socket, order && order.id)
    )
    |> assign_totals()
    |> put_flash(
      :error,
      "Penjualan #{sale.code} sudah tercatat dari keranjang ini dengan isi berbeda. " <>
        "Periksa struknya sebelum menerima pembayaran."
    )
  end

  # The copy's cart at today's prices, with what changed told to the cashier.
  defp refill_cart(socket, copy) do
    products =
      Catalog.list_products(socket.assigns.sale_scope, ids: Enum.map(copy.items, & &1.product_id))

    {cart, notes} =
      CartBackup.rebuild(
        copy.items,
        Map.new(products, &{&1.id, &1}),
        option_groups(products),
        socket.assigns.business_type
      )

    socket = load_table_orders(socket)
    order = still_taken(socket, copy.table_order_id)

    cond do
      copy.table_order_id && is_nil(order) ->
        socket
        |> save_cart()
        |> put_flash(:error, "Pesanan meja ini sudah diproses di kasir lain.")

      cart == [] ->
        socket
        |> assign(:table_order, order)
        |> release_table_order()
        |> save_cart()
        |> put_flash(:error, Enum.join(["Keranjang tidak bisa dipulihkan." | notes], " "))

      true ->
        socket
        |> assign(
          cart: cart,
          cart_key: copy.key,
          table_order: order,
          discount: copy.discount,
          tax: copy.tax,
          amount_paid: copy.amount_paid
        )
        |> restore_method(copy)
        |> assign_totals()
        |> put_flash(:info, Enum.join(["Keranjang dipulihkan." | notes], " "))
    end
  end

  # The order with this id while this shift still has it, among those loaded.
  defp still_taken(%{assigns: %{table_orders: orders, shift: shift}}, id),
    do:
      Enum.find(orders, &(&1.id == id and &1.status == "taken" and &1.taken_shift_id == shift.id))

  # A method, an account or a customer that is gone is chosen again.
  defp restore_method(socket, copy) do
    if List.keymember?(socket.assigns.methods, copy.payment_method, 0) do
      socket
      |> assign(
        payment_method: copy.payment_method,
        down_payment: copy.down_payment,
        due_date: copy.due_date || socket.assigns.due_date
      )
      |> restore_account(copy.transfer_account_id)
      |> restore_customer(copy.customer_id)
    else
      socket
    end
  end

  defp restore_account(socket, id) do
    if Enum.any?(socket.assigns.transfer_accounts, &(&1.id == id)),
      do: assign(socket, :transfer_account_id, id),
      else: socket
  end

  defp restore_customer(socket, id) do
    case id && Customers.get_customer(id) do
      nil -> socket
      customer -> pick_credit_customer(socket, customer)
    end
  end

  defp tapped(socket, product) do
    with true <- product.id in socket.assigns.asking,
         %{} = fresh <- menu_product(socket, product.id) do
      choose(socket, fresh, option_groups([fresh]))
    else
      false -> add_line(socket, Cart.line(product, 1))
      nil -> off_the_menu(socket, product)
    end
  end

  defp edit_line(socket, line) do
    case menu_product(socket, line.product_id) do
      nil ->
        off_the_menu(socket, line)

      product ->
        groups = option_groups([product])[product.id] || []
        assign(socket, :picker, OptionPicker.edit(line, product, groups))
    end
  end

  defp off_the_menu(socket, %{name: name}),
    do: put_flash(socket, :error, "#{name} sudah tidak dijual.")

  # A menu item with options is asked about first; anything else goes straight
  # into the cart.
  defp choose(socket, product, groups) do
    groups = groups[product.id] || []

    if MenuOptions.offered(groups) == [],
      do: add_line(socket, Cart.line(product, 1)),
      else: assign(socket, :picker, OptionPicker.new(product, groups))
  end

  defp add_line(socket, line), do: assign(socket, :cart, Cart.add(socket.assigns.cart, line))

  # A menu item still sold in the open shift's store, or nil.
  defp menu_product(socket, id) do
    socket.assigns.sale_scope
    |> Catalog.list_products(ids: [id], kind: "menu", active: true)
    |> List.first()
  end

  # The popup's answer: into the cart when it holds, else asked again.
  defp picked(socket, picker) do
    fit = OptionPicker.fit(picker)

    case {fit, MenuOptions.clean_note(picker.note)} do
      {_fit, {:error, :note_too_long}} ->
        assign(socket, :picker, %{picker | error: error_message(:note_too_long)})

      {%{missing: [], dropped?: false}, {:ok, note}} ->
        socket
        |> put_picked(picker, Cart.line(picker.product, 1, fit, note))
        |> assign(:picker, nil)
        |> assign_totals()

      {%{dropped?: dropped?}, _note} ->
        error = if dropped?, do: "Pilihan berubah. Periksa lagi."
        chosen = Enum.map(fit.options, & &1.id)
        assign(socket, :picker, %{picker | chosen: chosen, error: error})
    end
  end

  defp put_picked(socket, %{line_id: nil}, line), do: add_line(socket, line)

  defp put_picked(socket, %{line_id: id, which: which}, line),
    do: assign(socket, :cart, Cart.replace(socket.assigns.cart, id, line, which))

  # What the popup's units cost, as the cart will show it.
  defp picker_price(picker, promotions) do
    line = Cart.line(picker.product, OptionPicker.units(picker), OptionPicker.fit(picker))
    [line] |> price_cart(promotions) |> cart_subtotal()
  end

  # Prices, promotions and options as they are now, after a refused sale; what
  # was dropped is named instead of the general message.
  defp reprice(socket) do
    {socket, dropped} = socket |> reload_promotions() |> load_products() |> refresh_cart()

    if dropped == [],
      do: socket,
      else: put_flash(socket, :error, dropped_message(dropped) <> " Periksa lagi.")
  end

  defp hold_cart(socket, note) do
    {items, attrs} = screen_cart(socket)
    HeldCarts.hold(socket.assigns.current_user, items, Map.put(attrs, :note, blank_to_nil(note)))
  end

  # The cart on the screen as `HeldCarts` takes it.
  defp screen_cart(socket) do
    items =
      Enum.map(socket.assigns.cart, &Map.take(&1, [:product_id, :quantity, :options, :note]))

    {items, %{discount: to_dec(socket.assigns.discount), tax: to_dec(socket.assigns.tax)}}
  end

  # A taken table order into the (empty) cart, at today's prices. Items no
  # longer sold and options no longer there are left out and named. Nothing
  # left: the order goes back to the queue.
  defp fill_table_order(socket, order) do
    ids = Enum.map(order.items, & &1.product_id)

    products =
      socket.assigns.sale_scope
      |> Catalog.list_products(ids: ids, active: true, kind: "menu")
      |> Map.new(&{&1.id, &1})

    groups = option_groups(Map.values(products))

    lines =
      for item <- order.items,
          product = products[item.product_id],
          do: ordered_line(product, item, groups[product.id] || [])

    dropped = for {%{name: name}, [_ | _] = lost} <- lines, do: {name, lost}

    socket =
      socket
      |> assign(
        cart: lines |> Enum.map(&elem(&1, 0)) |> Cart.merge(),
        table_order: order,
        table_orders_open: false,
        cart_open: true
      )
      |> assign_totals()

    if lines == [] do
      socket
      |> release_table_order()
      |> put_flash(:error, "Menu pesanan ini sudah tidak dijual.")
    else
      gone = if length(lines) < length(order.items), do: "Sebagian item sudah tidak dijual."
      flash_all(socket, [gone, dropped_message(dropped)])
    end
  end

  # An order item as a cart line, and the names of its options that are gone. An
  # item without options, as from before its menu item had any, starts with the
  # defaults.
  defp ordered_line(product, %{options: []} = item, groups) do
    fit = MenuOptions.fit(groups, MenuOptions.defaults(groups))
    {Cart.line(product, item.quantity, fit, item.note), []}
  end

  defp ordered_line(product, item, groups) do
    options = Enum.map(item.options, &%{id: &1.option_id, name: &1.name})
    fit = MenuOptions.fit(groups, Enum.map(options, & &1.id))

    {Cart.line(product, item.quantity, fit, item.note),
     Cart.lost(%{options: options}, fit.options)}
  end

  # Several messages in one flash; blank ones are left out.
  defp flash_all(socket, messages) do
    case Enum.reject(messages, &(&1 in [nil, ""])) do
      [] -> socket
      messages -> put_flash(socket, :info, Enum.join(messages, " "))
    end
  end

  # A cart that comes back empty brings no discount or tax to the next customer.
  defp fill_cart(socket, %{items: []}), do: socket

  defp fill_cart(socket, resumed) do
    assign(socket,
      cart:
        resumed.items
        |> Enum.map(&Cart.line(&1.product, &1.quantity, &1, &1.note))
        |> Cart.merge(),
      discount: amount_field(resumed.discount),
      tax: amount_field(resumed.tax)
    )
  end

  defp resumed_flash(socket, %{items: []}),
    do: put_flash(socket, :info, "Keranjang kembali kosong: barangnya sudah tidak dijual.")

  defp resumed_flash(socket, %{adjusted: adjusted, items: items}) do
    stock = if adjusted > 0, do: "#{adjusted} barang disesuaikan dengan stok."
    dropped = for %{dropped: [_ | _] = names} = item <- items, do: {item.product.name, names}

    flash_all(socket, [stock, dropped_message(dropped)])
  end

  # A held amount back in its field: empty for none, as the cashier left it.
  defp amount_field(amount) do
    if Decimal.equal?(amount, 0),
      do: "",
      else: amount |> Decimal.normalize() |> Decimal.to_string(:normal)
  end

  # A held cart's label in the list: its note, or what it holds.
  defp held_label(%{note: note}, _store) when is_binary(note) and note != "", do: note

  defp held_label(held, store) do
    time = held.inserted_at |> LocalTime.to_local(store) |> Calendar.strftime("%H:%M")
    "#{held.units} item · #{format_price(held.total)} · #{time}"
  end

  @doc "How long ago a cart was held, for the list: \"5 menit lalu\"."
  def held_age(inserted_at, now \\ NaiveDateTime.utc_now()) do
    seconds = NaiveDateTime.diff(now, inserted_at)

    cond do
      seconds < 60 -> "baru saja"
      seconds < 3600 -> "#{div(seconds, 60)} menit lalu"
      seconds < 86_400 -> "#{div(seconds, 3600)} jam lalu"
      true -> "#{div(seconds, 86_400)} hari lalu"
    end
  end

  defp update_qty(socket, id, qty),
    do: assign(socket, :cart, Cart.set_quantity(socket.assigns.cart, id, qty))

  defp remove_item(socket, id),
    do: assign(socket, :cart, Cart.remove(socket.assigns.cart, id))

  defp reset_cart(socket) do
    socket
    |> assign(
      # One cart, at most one sale: see Sales.create_sale/3.
      cart_key: Ecto.UUID.generate(),
      table_order: nil,
      picker: nil,
      cart: [],
      discount: "",
      tax: "",
      amount_paid: "",
      payment_method: "cash",
      search: "",
      credit_customer: nil,
      credit_available: nil,
      down_payment: "",
      due_date: default_due_date(socket)
    )
    |> reload_promotions()
    |> assign_totals()
    |> load_products()
  end

  # A credit note is due in 30 days unless the cashier changes it, counted in
  # the open shift's store.
  defp default_due_date(socket) do
    socket.assigns.sale_scope.store
    |> LocalTime.today()
    |> Date.add(30)
    |> Date.to_iso8601()
  end

  defp find_customers(q, opts) do
    if String.trim(q) == "",
      do: [],
      else: q |> then(&Customers.list_customers([q: &1] ++ opts)) |> Enum.take(8)
  end

  defp pick_credit_customer(socket, customer) do
    assign(socket,
      credit_customer: customer,
      credit_available: Customers.available_credit(customer),
      credit_query: "",
      credit_results: []
    )
  end

  defp load_receivable(socket, customer) do
    balance = Customers.balance(customer)

    assign(socket,
      receivable_customer: customer,
      receivable_balance: balance,
      receivable_notes: Customers.open_notes(customer)
    )
  end

  @banknotes [5_000, 10_000, 20_000, 50_000, 100_000]

  # Banknote amounts that would cover the total, for the quick-cash buttons.
  defp quick_amounts(total) do
    Enum.filter(@banknotes, &(not Decimal.lt?(Decimal.new(&1), total)))
  end

  # What a promotion's reminder tells to add. Its choice too when the cart has the
  # product at another price: that one wouldn't be free.
  defp to_add(line, cart) do
    other_price? =
      Enum.any?(cart, fn item ->
        item.product_id == line.product_id and
          not Decimal.equal?(item.unit_price, line.unit_price)
      end)

    if other_price?, do: "#{line.name} (#{choice_name(line.options)})", else: line.name
  end

  defp choice_name([]), do: "tanpa tambahan"
  defp choice_name(options), do: MenuOptions.label(options)

  defp cart_units(cart), do: Enum.reduce(cart, 0, &(&1.quantity + &2))

  # Every change of the cart or its payment ends here.
  defp assign_totals(socket) do
    promotions = socket.assigns[:promotions] || []

    {priced, spend} =
      socket.assigns.cart |> price_cart(promotions) |> Promotions.spend(promotions)

    # The subtotal shown is before the note's own promotion, all else goes by
    # what is left after it.
    subtotal = cart_subtotal(priced)
    net = Decimal.sub(subtotal, spend.spend_discount)
    discount = to_dec(socket.assigns.discount)
    tax = to_dec(socket.assigns.tax)
    total = net |> Decimal.sub(discount) |> Decimal.add(tax)
    {change, paid_ok} = tendered(socket.assigns, total)

    amount_error =
      amount_error({net, base_name(spend)}, discount, tax, socket.assigns[:discount_limit])

    credit? = socket.assigns.payment_method == "credit"
    credit_error = if credit?, do: credit_error(socket.assigns, total)

    assign(socket,
      priced_cart: priced,
      promo_saving: Enum.reduce(priced, Decimal.new(0), &Decimal.add(&2, &1.discount)),
      promo_reminders: Promotions.reminders(priced, promotions),
      spend: spend,
      spend_reminder: Promotions.spend_reminder(priced, promotions),
      subtotal: subtotal,
      total: total,
      change_due: change,
      amount_error: amount_error,
      credit_error: credit_error,
      can_checkout:
        socket.assigns[:shift] != nil and Cart.complete?(socket.assigns.cart) and
          is_nil(amount_error) and paid_ok and
          credit_ok?(credit?, socket.assigns.credit_customer, credit_error) and
          (socket.assigns.payment_method != "transfer" or
             socket.assigns[:transfer_account_id] != nil)
    )
    |> save_cart()
  end

  # Cash must cover the total and may leave change. Non-cash is settled for the
  # exact total: no tendered amount, no change.
  defp tendered(%{payment_method: "cash", amount_paid: amount_paid}, total) do
    paid = to_dec(amount_paid)
    {Decimal.sub(paid, total), not Decimal.lt?(paid, total)}
  end

  defp tendered(_assigns, _total), do: {Decimal.new(0), true}

  # Why a sale that can_checkout refuses can't be completed: the button is off
  # then, so this answers a stale screen.
  defp checkout_problem(assigns) do
    case Cart.incomplete(assigns.cart) do
      nil -> payment_problem(assigns)
      line -> incomplete_message(line)
    end
  end

  defp payment_problem(assigns) do
    cond do
      assigns.amount_error -> assigns.amount_error
      assigns.credit_error -> assigns.credit_error
      is_nil(assigns[:shift]) -> error_message(:no_open_shift)
      assigns.cart == [] -> error_message(:empty_cart)
      assigns.payment_method == "credit" -> error_message(:customer_required)
      assigns.payment_method == "transfer" -> error_message(:transfer_account_required)
      true -> error_message(:insufficient_payment)
    end
  end

  defp credit_ok?(false, _customer, _error), do: true
  defp credit_ok?(true, customer, error), do: customer != nil and is_nil(error)

  # Same rules Sales.create_sale/3 and Customers.lock_for_credit/2 enforce for
  # a credit sale; shown inline so the cashier knows why it can't be completed.
  defp credit_error(%{credit_customer: nil}, _total), do: nil

  defp credit_error(assigns, total) do
    down_payment = to_dec(assigns.down_payment)
    debt = Decimal.sub(total, down_payment)

    cond do
      not assigns.credit_customer.active ->
        "Pelanggan nonaktif."

      Decimal.negative?(down_payment) or not Decimal.lt?(down_payment, total) ->
        error_message(:down_payment_too_high)

      Decimal.gt?(debt, assigns.credit_available) ->
        "Melebihi limit piutang #{format_price(Decimal.max(assigns.credit_available, 0))}."

      true ->
        nil
    end
  end

  # Same rules Sales.create_sale/3 enforces; shown inline so the cashier knows
  # why Complete Sale is disabled.
  defp amount_error({net, of}, discount, tax, limit) do
    cond do
      Decimal.negative?(discount) -> "Diskon tidak boleh negatif."
      Decimal.gt?(discount, net) -> "Diskon tidak boleh melebihi #{of}."
      over_limit?(discount, net, limit) -> limit_message(limit, of)
      Decimal.negative?(tax) -> "Pajak tidak boleh negatif."
      true -> nil
    end
  end

  defp over_limit?(_discount, _net, nil), do: false

  defp over_limit?(discount, net, limit),
    do: Decimal.gt?(discount, net |> Decimal.mult(limit) |> Decimal.div(100))

  # What a manual discount goes by, as its messages call it.
  defp base_name(%{promotion_id: nil}), do: "subtotal"
  defp base_name(_spend), do: "subtotal setelah promo"

  defp limit_message(limit, of),
    do:
      "Diskon maksimal #{limit |> Decimal.normalize() |> Decimal.to_string(:normal)}% dari #{of}."

  # Each cart line with its promotion (discount, name) and net line total.
  defp price_cart(cart, promotions) do
    cart
    |> Enum.map(
      &Map.put(&1, :product, %{
        id: &1.product_id,
        category_id: &1[:category_id],
        consignment: &1[:consignment] || false
      })
    )
    |> Promotions.apply(promotions)
    |> Enum.map(
      &Map.put(
        &1,
        :line_total,
        Decimal.sub(Decimal.mult(&1.unit_price, &1.quantity), &1.discount)
      )
    )
  end

  defp cart_subtotal(priced),
    do: Enum.reduce(priced, Decimal.new(0), &Decimal.add(&2, &1.line_total))

  # JS.push value:%{id: ...} sends the id as a JSON number (integer), but form
  # params would send a string — handle both.
  defp to_int(id) when is_integer(id), do: id
  defp to_int(id) when is_binary(id), do: String.to_integer(id)

  # An id typed into the page: a number, or nil (which matches no account).
  defp parse_id(text) do
    case Integer.parse(text) do
      {id, ""} -> id
      _ -> nil
    end
  end

  # After a refusal the choices were read again: a transfer refusal is worded
  # for the accounts left.
  defp refused(socket, reason) when reason in @transfer_refusals,
    do:
      put_flash(socket, :error, TransferRefusal.message(reason, socket.assigns.transfer_accounts))

  defp refused(socket, reason), do: put_flash(socket, :error, error_message(reason))

  defp to_dec(nil), do: Decimal.new(0)
  defp to_dec(%Decimal{} = d), do: d

  defp to_dec(s) when is_binary(s) do
    case s |> String.trim() |> Decimal.parse() do
      {d, _} -> d
      :error -> Decimal.new(0)
    end
  end

  defp to_dec(_), do: Decimal.new(0)

  defp error_message(:empty_cart), do: "Cart is empty."
  defp error_message(:insufficient_payment), do: "Amount paid is less than the total."
  defp error_message(:invalid_discount), do: "Diskon harus antara 0 dan subtotal."
  defp error_message(:invalid_tax), do: "Pajak tidak boleh negatif."

  defp error_message(:payment_method_off),
    do: "Metode pembayaran ini tidak aktif. Pilih yang lain."

  defp error_message(reason) when reason in @transfer_refusals,
    do: TransferRefusal.message(reason, [])

  defp error_message(:no_open_shift), do: "Shift belum dibuka atau sudah ditutup."
  defp error_message({:insufficient_stock, name}), do: "Insufficient stock for #{name}."
  defp error_message({:not_sold_here, name}), do: "#{name} hanya dijual di kedai."
  defp error_message({:options_changed, name}), do: "Pilihan #{name} berubah. Periksa lagi."
  defp error_message(:note_too_long), do: "Catatan paling banyak 100 huruf."
  defp error_message(:quantity_too_large), do: "Jumlah menu paling banyak 999 per baris."
  defp error_message(:over_credit_limit), do: "Melebihi limit piutang pelanggan."
  defp error_message(:customer_inactive), do: "Pelanggan nonaktif."
  defp error_message(:customer_required), do: "Pilih pelanggan dulu."

  defp error_message(:down_payment_too_high),
    do: "Uang muka harus kurang dari total; pakai bayar tunai."

  defp error_message(:invalid_due_date), do: "Jatuh tempo tidak boleh sebelum hari ini."
  defp error_message(:over_balance), do: "Melebihi sisa utang."
  defp error_message(:discount_over_limit), do: "Diskon melebihi batas yang diatur admin."

  defp error_message(:prices_changed),
    do: "Harga atau promo berubah. Cek total baru, lalu bayar lagi."

  defp error_message(:not_found), do: "Pelanggan tidak ditemukan."
  defp error_message(_), do: "Could not complete the sale."

  # The MoneyInput hook submits a thousands-formatted string (e.g. "100.000");
  # strip the separators so it parses as integer Rupiah on the server.
  defp strip_money(value) when is_binary(value), do: String.replace(value, ~r/\D/, "")
  defp strip_money(value), do: value

  defp blank_to_nil(nil), do: nil

  defp blank_to_nil(value) when is_binary(value),
    do: if(String.trim(value) == "", do: nil, else: value)

  defp movement_category_options do
    [
      {"expense", "Pengeluaran (beli keperluan)"},
      {"cash_drop", "Setor ke brankas"},
      {"cash_in", "Uang masuk / tambah modal"},
      {"consignment_payment", "Bayar konsinyasi"}
    ]
  end

  # Refunds are booked by Sales.return_sale/2 and Customers.refund_overpayment/3,
  # so they are not in the options above.
  defp movement_label("refund"), do: "Refund retur"
  defp movement_label("customer_refund"), do: "Kembalikan kelebihan"

  defp movement_label(category) do
    movement_category_options()
    |> List.keyfind(category, 0)
    |> case do
      {_value, label} -> label
      nil -> category
    end
  end

  defp movement_sign("in"), do: "+"
  defp movement_sign(_), do: "−"

  defp transfer_label(account), do: Zahlungs.TransferAccounts.label(account)

  defp shown_label(nil), do: nil
  defp shown_label(account), do: transfer_label(account)

  # The account of the repayment form: the one picked, or the lone one.
  defp repayment_account(%{transfer_accounts: accounts, repayment_account_id: picked}) do
    Enum.find(accounts, &("#{&1.id}" == "#{picked}")) ||
      case accounts do
        [account] -> account
        _ -> nil
      end
  end

  # A debt is repaid with any method that is on, except by more credit.
  defp repayment_options(methods),
    do: for({value, label} <- methods, value != "credit", do: {label, value})

  attr :item, :map, required: true

  # What was chosen with a cart line, and its note.
  defp choice(assigns) do
    ~H"""
    <p :if={@item.options != []} class="text-body-sm">{MenuOptions.label(@item.options)}</p>
    <p :if={@item.note} class="text-body-sm">Catatan: {@item.note}</p>
    """
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id="cashier-beeper" phx-hook="Beeper" class="hidden"></div>
    <%!-- Keeps a copy of the cart on this tablet (see CartBackup). --%>
    <div id="cart-keeper" phx-hook="CartKeeper" data-user-id={@current_user.id} class="hidden"></div>

    <div class="md3 -m-6 rounded-xl bg-surface p-4 text-on-surface sm:p-6">
      <.header>
        Cashier
        <:subtitle>Layar transaksi penjualan</:subtitle>
      </.header>

      <.md_card :if={is_nil(@shift)} variant="outlined" class="mt-6 max-w-sm p-6">
        <h3 class="text-title-lg">Open shift</h3>
        <.md_button
          :if={@closed_shift_id}
          variant="tonal"
          href={~p"/shifts/#{@closed_shift_id}/print"}
          target="_blank"
          rel="noopener"
          class="mt-2"
        >
          Cetak laporan tutup shift
        </.md_button>
        <p class="mt-1 text-body-md text-on-surface-variant">
          You must open a shift (enter the opening cash) before making sales.
        </p>
        <p :if={@current_scope.store} class="mt-1 text-body-md">
          Toko: <strong>{@current_scope.store.name}</strong>
        </p>
        <p :if={is_nil(@current_scope.store)} class="mt-1 text-body-md text-warning">
          Pilih satu toko di menu atas dulu — shift dibuka untuk satu toko.
        </p>
        <form phx-submit="open_shift" class="mt-4">
          <.md_text_field
            id="opening-cash-input"
            name="opening_cash"
            value={@opening_cash}
            label="Opening cash (modal awal)"
            phx-hook="MoneyInput"
            data-strict
            phx-update="ignore"
            inputmode="numeric"
            placeholder="0"
            required
          />
          <.md_button class="mt-4 w-full">Open shift</.md_button>
        </form>
      </.md_card>

      <div
        :if={@shift}
        class="mt-4 flex flex-wrap items-center justify-between gap-3 rounded-md3-md bg-surface-container-low p-3"
      >
        <div class="min-w-0">
          <p :if={@sale_scope.store} class="text-title-sm">{@sale_scope.store.name}</p>
          <p class="text-body-sm text-on-surface-variant">
            Shift #{@shift.id} · opened {Calendar.strftime(Zahlungs.LocalTime.to_local(@shift.opened_at, @sale_scope.store), "%d %b %Y %H:%M")} · float {format_price(@shift.opening_cash)}
          </p>
        </div>
        <div class="flex items-center gap-2">
          <.md_button variant="outlined" type="button" phx-click="toggle_movement">Catat kas</.md_button>
          <.md_button variant="outlined" type="button" phx-click="toggle_close" class="!text-error">
            Close shift
          </.md_button>
        </div>
      </div>

      <.md_card :if={@shift && @movements != []} variant="outlined" class="mt-2 p-3 text-body-md">
        <p class="text-title-sm">Gerakan kas shift ini</p>
        <ul class="mt-1 divide-y divide-outline-variant">
          <li :for={m <- @movements} class="flex justify-between py-1">
            <span class="text-on-surface-variant">
              {movement_label(m.category)}
              <span :if={m.supplier}>· {m.supplier.name}</span>
              <span :if={m.note not in [nil, ""]}>· {m.note}</span>
            </span>
            <span class={if m.direction == "in", do: "text-primary", else: "text-error"}>
              {movement_sign(m.direction)}{format_price(m.amount)}
            </span>
          </li>
        </ul>
      </.md_card>

      <%!--
        Two panels side by side on a landscape tablet or wider (products left, cart
        right). On a portrait tablet or phone the products fill the screen and the
        cart is a bottom sheet opened from the bar pinned to the bottom.
      --%>
      <div :if={@shift} class="mt-4 grid grid-cols-1 gap-6 lg:grid-cols-5 md:landscape:grid-cols-5">
        <%!-- Product search + tiles --%>
        <div class="pb-24 lg:col-span-3 lg:pb-0 md:landscape:col-span-3 md:landscape:pb-0">
          <form phx-change="search" phx-submit="scan">
            <.md_search
              id="cashier-search"
              name="q"
              value={@search}
              placeholder={
                if @business_type == "coffee",
                  do: "Cari menu",
                  else: "Scan barcode or search name / SKU"
              }
              phx-debounce="200"
              autocomplete="off"
            >
              <:trailing :if={@business_type != "coffee"}>
                <button
                  type="button"
                  phx-click="toggle_camera"
                  aria-label={if @scanning, do: "Stop camera", else: "Scan with camera"}
                  class="md-state -mr-2 flex h-10 w-10 shrink-0 items-center justify-center rounded-full text-on-surface-variant"
                >
                  <.md_icon name={if @scanning, do: "close", else: "camera"} />
                </button>
              </:trailing>
            </.md_search>
            <p :if={@business_type != "coffee"} class="mt-1 px-4 text-body-sm text-on-surface-variant">
              Tip: a barcode scanner types the code and presses Enter to add the item.
            </p>
          </form>

          <div :if={@scanning and @business_type != "coffee"} class="mt-2">
            <video
              id="cashier-scanner"
              phx-hook="BarcodeScanner"
              phx-update="ignore"
              autoplay
              muted
              class="aspect-video w-full max-w-xs rounded-md3-md bg-black"
            >
            </video>
            <p class="mt-1 text-body-sm text-on-surface-variant">Point the camera at a barcode.</p>
          </div>

          <div class="mt-3 flex flex-wrap gap-2">
            <%!-- Piutang: a customer repays (part of) what they owe, into this shift. --%>
            <.md_chip :if={@receivables?} phx-click="toggle_receivable" selected={@receivable_open}>
              <:icon :if={not @receivable_open}><.md_icon name="person" class="-ml-1 h-[18px] w-[18px]" /></:icon>
              Piutang
            </.md_chip>
            <%!-- Carts put aside in this store (Tunda), to resume from any tablet. --%>
            <.md_chip :if={@held_count > 0} phx-click="toggle_held" selected={@held_open}>
              <:icon :if={not @held_open}><.md_icon name="history" class="-ml-1 h-[18px] w-[18px]" /></:icon>
              Ditunda ({@held_count})
            </.md_chip>
            <%!-- Orders sent from the tables' QR codes (coffee stores). --%>
            <.md_chip
              :if={@business_type == "coffee" and @shift}
              phx-click="toggle_table_orders"
              selected={@table_orders_open}
            >
              Pesanan meja ({Enum.count(@table_orders, &(&1.status == "new"))})
            </.md_chip>
          </div>

          <.md_card
            :if={@table_orders_open and @shift}
            id="table-orders"
            variant="outlined"
            class="mt-2 divide-y divide-outline-variant p-0"
          >
            <p :if={@table_orders == []} class="p-3 text-body-md text-on-surface-variant">
              Belum ada pesanan dari meja.
            </p>
            <div :for={order <- @table_orders} id={"table-order-#{order.id}"} class="flex items-start justify-between gap-2 p-3 text-body-md">
              <div class="min-w-0">
                <p class="truncate text-title-sm">Meja {order.table_number} · {order.customer_name}</p>
                <p class="text-body-sm text-on-surface-variant">
                  {length(order.items)} item · {held_age(order.inserted_at)}
                </p>
                <div :for={item <- order.items} class="text-body-sm">
                  <p>{item.quantity}× {item.name}</p>
                  <p
                    :for={text <- item_choice(item)}
                    class="break-words pl-4 text-on-surface-variant"
                  >
                    {text}
                  </p>
                </div>
              </div>
              <div class="flex shrink-0 gap-2">
                <.md_button
                  variant="tonal"
                  type="button"
                  phx-click={JS.push("take_table_order", value: %{id: order.id})}
                  class="offline-lock"
                >
                  Ambil
                </.md_button>
                <.md_button
                  :if={order.status == "new"}
                  variant="text"
                  type="button"
                  phx-click={JS.push("reject_table_order", value: %{id: order.id})}
                  data-confirm="Tolak pesanan ini?"
                  class="!text-error"
                >
                  Tolak
                </.md_button>
              </div>
            </div>
          </.md_card>

          <.md_card :if={@receivable_open} id="receivable-panel" variant="outlined" class="mt-2 p-3 text-body-md">
            <form phx-change="receivable_search" phx-submit="receivable_search">
              <.md_text_field
                type="search"
                name="q"
                value={@receivable_query}
                placeholder="Cari pelanggan (nama / no HP)"
                phx-debounce="250"
                autocomplete="off"
              />
            </form>
            <div
              :if={@receivable_results != []}
              class="mt-1 divide-y divide-outline-variant rounded-md3-xs border border-outline-variant"
            >
              <button
                :for={c <- @receivable_results}
                type="button"
                phx-click={JS.push("receivable_pick", value: %{id: c.id})}
                class="md-state block w-full px-3 py-2 text-left"
              >
                {c.name} <span class="text-body-sm text-on-surface-variant">{c.phone}</span>
              </button>
            </div>

            <div :if={@receivable_customer} class="mt-3">
              <div class="flex items-baseline justify-between">
                <p class="text-title-sm">{@receivable_customer.name}</p>
                <p>
                  {if Decimal.negative?(@receivable_balance), do: "Lebih bayar", else: "Sisa utang"}
                  <span class="font-medium">{format_price(Decimal.abs(@receivable_balance))}</span>
                </p>
              </div>
              <ul :if={@receivable_notes != []} class="mt-2 space-y-1 text-body-sm">
                <li :for={note <- @receivable_notes} class="flex justify-between">
                  <span>
                    {note.sale.code} · jatuh tempo {note.sale.due_date && Calendar.strftime(note.sale.due_date, "%d/%m/%Y")}
                  </span>
                  <span class={note.overdue? && "font-medium text-error"}>
                    {format_price(note.remaining)}{if note.overdue?, do: " · lewat"}
                  </span>
                </li>
              </ul>
              <form
                :if={Decimal.gt?(@receivable_balance, 0)}
                id="receive-payment-form"
                phx-change="repayment_change"
                phx-submit="receive_payment"
                class="mt-3 grid grid-cols-2 gap-2"
              >
                <.md_text_field
                  name="amount"
                  label="Jumlah"
                  inputmode="numeric"
                  value={Decimal.to_string(Decimal.round(@receivable_balance, 0, :down), :normal)}
                />
                <.md_text_field
                  type="select"
                  name="payment_method"
                  label="Cara bayar"
                  value={@repayment_method}
                  options={repayment_options(@methods)}
                />
                <div
                  :if={@repayment_method == "transfer" and @transfer_accounts != []}
                  id="repayment-transfer"
                  class="col-span-2"
                >
                  <.md_text_field
                    :if={length(@transfer_accounts) > 1}
                    type="select"
                    name="transfer_account_id"
                    label="Rekening tujuan"
                    value={@repayment_account_id}
                    prompt="Pilih rekening"
                    options={for a <- @transfer_accounts, do: {transfer_label(a), a.id}}
                  />
                  <%= if account = repayment_account(assigns) do %>
                    <input
                      :if={length(@transfer_accounts) == 1}
                      type="hidden"
                      name="transfer_account_id"
                      value={account.id}
                    />
                    <input type="hidden" name="transfer_expected" value={transfer_label(account)} />
                    <div class="mt-2 rounded-md3-md bg-surface-container px-3 py-2">
                      <p class="text-body-sm text-on-surface-variant">Transfer ke {account.bank_name}</p>
                      <p class="flex items-center gap-1 text-title-md tabular-nums">
                        {account.account_number}
                        <.md_copy_button value={account.account_number} />
                      </p>
                      <p class="text-body-sm">a.n. {account.account_holder}</p>
                    </div>
                  <% end %>
                </div>
                <div class="col-span-2">
                  <.md_text_field name="note" maxlength="255" placeholder="Catatan (opsional)" />
                </div>
                <.md_button class="col-span-2">Terima pelunasan</.md_button>
              </form>
              <p :if={@last_payment} class="mt-2 text-body-sm">
                <.link
                  href={~p"/customer_payments/#{@last_payment.id}/receipt"}
                  target="_blank"
                  class="text-primary hover:underline"
                >
                  Cetak struk pelunasan
                </.link>
              </p>
            </div>
          </.md_card>

          <.md_card
            :if={@held_count > 0 and @held_open}
            id="held-carts"
            variant="outlined"
            class="mt-2 divide-y divide-outline-variant p-0"
          >
            <div :for={held <- @held} id={"held-#{held.id}"} class="flex items-center justify-between gap-2 p-3 text-body-md">
              <div class="min-w-0">
                <p class="truncate text-title-sm">{held_label(held, @sale_scope.store)}</p>
                <p class="text-body-sm text-on-surface-variant">{held_age(held.inserted_at)}</p>
              </div>
              <div class="flex shrink-0 gap-2">
                <.md_button
                  variant="tonal"
                  type="button"
                  phx-click={JS.push("resume_held", value: %{id: held.id})}
                  class="offline-lock"
                >
                  Lanjutkan
                </.md_button>
                <.md_button
                  variant="text"
                  type="button"
                  phx-click={JS.push("delete_held", value: %{id: held.id})}
                  data-confirm="Hapus keranjang tertunda ini?"
                  class="!text-error"
                >
                  Hapus
                </.md_button>
              </div>
            </div>
          </.md_card>

          <div class="mt-3 flex gap-2 overflow-x-auto pb-1 [scrollbar-width:none]" role="group" aria-label="Kategori">
            <.md_chip phx-click={JS.push("set_category", value: %{id: ""})} selected={is_nil(@category_id)}>
              Semua
            </.md_chip>
            <.md_chip
              :for={{name, id} <- @category_options}
              phx-click={JS.push("set_category", value: %{id: id})}
              selected={@category_id == id}
            >
              {name}
            </.md_chip>
          </div>

          <div class="mt-3 grid grid-cols-2 gap-3 sm:grid-cols-3">
            <button
              :for={product <- @results}
              type="button"
              phx-click={JS.push("add", value: %{id: product.id})}
              disabled={not is_nil(unsellable(product, @business_type))}
              class="offline-lock md-state group flex min-h-[88px] flex-col justify-start rounded-md3-md bg-surface-container-low p-3 text-left disabled:!opacity-100"
            >
              <span
                :if={@business_type == "coffee"}
                class="mb-2 flex h-16 w-full items-center justify-center overflow-hidden rounded-md3-sm bg-surface-container-high text-on-surface-variant group-disabled:opacity-50"
              >
                <img
                  :if={product.image_url}
                  src={product.image_url}
                  alt=""
                  class="h-full w-full object-cover"
                />
                <.md_icon :if={is_nil(product.image_url)} name="coffee" />
              </span>
              <span class="block text-title-sm line-clamp-2 group-disabled:text-on-surface-variant">{product.name}</span>
              <span class="mt-1 block text-label-lg text-primary group-disabled:text-on-surface-variant">{format_price(product.price)}</span>
              <span
                :if={product.kind == "goods" and product.stock > 0}
                class="mt-1 block text-body-sm text-on-surface-variant"
              >
                Stok {product.stock}
              </span>
              <span :if={product.kind == "goods" and product.stock <= 0} class="mt-1 block text-body-sm text-error">
                Habis
              </span>
            </button>
          </div>
          <p :if={@results == []} class="mt-3 text-body-md text-on-surface-variant">
            {if @business_type == "coffee",
              do: "Tidak ada menu yang cocok.",
              else: "Tidak ada produk berstok yang cocok."}
          </p>
        </div>

        <%!-- Cart + payment: a panel on wide screens, a bottom sheet on phones. --%>
        <.md_sheet id="cart-sheet" open={@cart_open} on_close="toggle_cart" class="lg:col-span-2 md:landscape:col-span-2">
          <div class="rounded-md3-lg bg-surface-container-lowest p-4 lg:sticky lg:top-20 lg:max-h-[calc(100vh-6rem)] lg:overflow-y-auto md:landscape:sticky md:landscape:top-20 md:landscape:max-h-[calc(100vh-6rem)] md:landscape:overflow-y-auto">
            <div class="flex items-center justify-between">
              <h3 class="text-title-md">Cart</h3>
              <.md_button variant="text" type="button" phx-click="toggle_cart" class="lg:hidden md:landscape:hidden">
                Tutup
              </.md_button>
            </div>

            <div :if={@table_order} class="mt-2 flex items-center justify-between gap-2 rounded-md3-md bg-secondary-container p-2 text-on-secondary-container">
              <p class="text-title-sm">Meja {@table_order.table_number} · {@table_order.customer_name}</p>
              <.md_button variant="text" type="button" phx-click="release_table_order">
                Kembalikan ke antrean
              </.md_button>
            </div>

            <p :if={@cart == []} class="mt-3 text-body-md text-on-surface-variant">
              Cart is empty. Add products to begin.
            </p>

            <table :if={@cart != []} class="mt-3 w-full text-body-md">
              <tr :for={item <- @priced_cart} class="border-t border-outline-variant">
                <td class="py-2">
                  <p class="text-body-lg">{item.name}</p>
                  <.choice item={item} />
                  <p :if={item.missing != []} class="text-body-sm text-error">
                    Pilih {Enum.join(item.missing, ", ")}
                  </p>
                  <p class="text-body-sm text-on-surface-variant">{format_price(item.unit_price)} each</p>
                  <p :if={promoted?(item)} class="text-body-sm text-warning">
                    {item.promotion_name} −{format_price(item.discount)}
                  </p>
                  <.md_button
                    :if={item.kind == "menu"}
                    variant={if item.missing == [], do: "text", else: "tonal"}
                    type="button"
                    phx-click={JS.push("edit_line", value: %{id: item.id})}
                    aria-label={"Ubah #{item.name}"}
                    class={["offline-lock", if(item.missing == [], do: "-ml-3", else: "mt-1")]}
                  >
                    Ubah
                  </.md_button>
                </td>
                <td class="py-2">
                  <div class="flex items-center gap-2">
                    <.md_button
                      variant="outlined"
                      type="button"
                      phx-click={JS.push("dec", value: %{id: item.id})}
                      aria-label="Kurangi"
                      class="offline-lock !h-11 !w-11 !px-0"
                    >
                      <.md_icon name="minus" />
                    </.md_button>
                    <span class="min-w-[1.5rem] text-center text-title-sm">{item.quantity}</span>
                    <.md_button
                      variant="tonal"
                      type="button"
                      phx-click={JS.push("inc", value: %{id: item.id})}
                      aria-label="Tambah"
                      class="offline-lock !h-11 !w-11 !px-0"
                    >
                      <.md_icon name="plus" />
                    </.md_button>
                  </div>
                </td>
                <td class="py-2 text-right">
                  <span :if={promoted?(item)} class="block text-body-sm text-on-surface-variant line-through">
                    {format_price(Decimal.mult(item.unit_price, item.quantity))}
                  </span>
                  {format_price(item.line_total)}
                </td>
                <td class="py-2 text-right">
                  <.link
                    phx-click={JS.push("remove", value: %{id: item.id})}
                    class="offline-lock text-label-md text-error"
                  >
                    remove
                  </.link>
                </td>
              </tr>
            </table>

            <p :for={reminder <- @promo_reminders} role="status" class="mt-2 text-body-md text-warning">
              {reminder.offer}: tambah {reminder.add} {to_add(reminder.line, @cart)} lagi, gratis
            </p>
            <p :if={@spend_reminder} role="status" class="mt-2 text-body-md text-warning">
              {@spend_reminder.offer}: kurang {format_price(@spend_reminder.missing)} lagi{if @spend_reminder.consignment?, do: " (barang titipan tidak dihitung)"}
            </p>

            <%!-- No phx-update="ignore" here: the server empties these for the next customer and
            refills them from a held cart. --%>
            <form phx-change="payment" class="mt-4 space-y-2">
              <div class="grid grid-cols-2 gap-3">
                <.md_text_field
                  id="discount-input"
                  name="discount"
                  value={AmountInput.show(@discount)}
                  label="Discount"
                  phx-hook="MoneyInput"
                  inputmode="numeric"
                />
                <.md_text_field
                  id="tax-input"
                  name="tax"
                  value={AmountInput.show(@tax)}
                  label="Tax"
                  phx-hook="MoneyInput"
                  inputmode="numeric"
                />
              </div>
              <p :if={@amount_error && @cart != []} class="text-body-md text-error">{@amount_error}</p>
            </form>

            <div :if={length(@methods) > 1} class="mt-3">
              <span class="text-body-sm text-on-surface-variant">Payment method</span>
              <.md_segmented
                name="payment_method"
                value={@payment_method}
                options={@methods}
                event="set_payment_method"
                value_key={:method}
                class="mt-1"
              />
            </div>

            <div :if={@payment_method == "cash"} class="mt-3">
              <.md_text_field
                id="amount-paid"
                value={AmountInput.show(@amount_paid)}
                label="Amount paid"
                phx-hook="CurrencyInput"
                phx-update="ignore"
                inputmode="numeric"
                placeholder="0"
              />
            </div>
            <div
              :if={@payment_method == "cash" and @cart != []}
              class="mt-2 flex flex-wrap gap-2"
              role="group"
              aria-label="Nominal cepat"
            >
              <.md_chip
                kind="assist"
                phx-click={JS.push("quick_cash", value: %{amount: "exact"})}
                class="offline-lock"
              >
                Uang pas
              </.md_chip>
              <.md_chip
                :for={amount <- quick_amounts(@total)}
                kind="assist"
                data-quick-cash={amount}
                phx-click={JS.push("quick_cash", value: %{amount: amount})}
                class="offline-lock"
              >
                {format_price(amount)}
              </.md_chip>
            </div>
            <p :if={@payment_method not in ["cash", "credit"]} class="mt-2 text-body-md text-on-surface-variant">
              Dibayar pas sejumlah total ({payment_method_label(@payment_method)}).
            </p>
            <div :if={@payment_method == "transfer"} id="transfer-accounts" class="mt-2">
              <p :if={length(@transfer_accounts) == 1} class="text-body-md">
                Ke {transfer_label(hd(@transfer_accounts))}
              </p>
              <div
                :if={length(@transfer_accounts) > 1}
                class="flex flex-wrap gap-2"
                role="group"
                aria-label="Rekening tujuan"
              >
                <.md_chip
                  :for={account <- @transfer_accounts}
                  selected={account.id == @transfer_account_id}
                  phx-click={JS.push("set_transfer_account", value: %{id: account.id})}
                >
                  {account.bank_name} {account.account_number}
                </.md_chip>
              </div>
              <p :if={is_nil(@transfer_account_id)} class="mt-1 text-body-sm text-error">
                Pilih rekening tujuan transfer.
              </p>
            </div>

            <%!-- Piutang: who owes the rest, how much is paid now, and when the rest is due. --%>
            <div
              :if={@payment_method == "credit"}
              id="credit-panel"
              class="mt-3 rounded-md3-md bg-warning-container p-3 text-body-md text-on-warning-container"
            >
              <%= if @credit_customer do %>
                <div class="flex items-start justify-between gap-2">
                  <div>
                    <p class="text-title-sm">{@credit_customer.name}</p>
                    <p class="text-body-sm">
                      Utang {format_price(Decimal.sub(@credit_customer.credit_limit, @credit_available))} · Limit {format_price(@credit_customer.credit_limit)} · Sisa limit {format_price(Decimal.max(@credit_available, 0))}
                    </p>
                  </div>
                  <.md_button variant="text" type="button" phx-click="credit_clear">Ganti</.md_button>
                </div>
                <form phx-change="credit_fields" class="mt-2 grid grid-cols-2 gap-2">
                  <.md_text_field
                    name="down_payment"
                    value={@down_payment}
                    label="Uang muka (tunai)"
                    inputmode="numeric"
                    placeholder="0"
                  />
                  <.md_text_field type="date" name="due_date" value={@due_date} label="Jatuh tempo" />
                </form>
                <p :if={@credit_customer && Decimal.equal?(@credit_customer.credit_limit, 0)} class="mt-1 text-body-sm">
                  Limit piutang diatur admin.
                </p>
              <% else %>
                <form phx-change="credit_search" phx-submit="credit_search">
                  <.md_text_field
                    type="search"
                    name="q"
                    value={@credit_query}
                    placeholder="Cari pelanggan (nama / no HP)"
                    phx-debounce="250"
                    autocomplete="off"
                  />
                </form>
                <div
                  :if={@credit_results != []}
                  class="mt-1 divide-y divide-outline-variant rounded-md3-xs border border-outline-variant bg-surface-container-lowest"
                >
                  <button
                    :for={c <- @credit_results}
                    type="button"
                    phx-click={JS.push("credit_pick", value: %{id: c.id})}
                    class="md-state block w-full px-3 py-2 text-left text-on-surface"
                  >
                    {c.name} <span class="text-body-sm text-on-surface-variant">{c.phone}</span>
                  </button>
                </div>
                <form phx-submit="credit_new" class="mt-2 flex flex-wrap items-end gap-2">
                  <div class="min-w-0 flex-1">
                    <.md_text_field name="name" maxlength="80" placeholder="Nama pelanggan baru" />
                  </div>
                  <div class="w-28">
                    <.md_text_field name="phone" maxlength="20" placeholder="No HP" inputmode="tel" />
                  </div>
                  <.md_button variant="text" type="submit">+ Pelanggan baru</.md_button>
                </form>
              <% end %>
              <p :if={@credit_error && @cart != []} class="mt-2 text-body-md text-error">{@credit_error}</p>
            </div>

            <dl class="mt-4 space-y-1 border-t border-outline-variant pt-3 text-body-md">
              <.receipt_row
                :if={Decimal.gt?(@promo_saving, 0)}
                label="Hemat promo"
                value={"−" <> format_price(@promo_saving)}
              />
              <.receipt_row label="Subtotal" value={format_price(@subtotal)} />
              <.spend_row spend={@spend} />
              <.receipt_row label="Total" value={format_price(@total)} bold />
              <.receipt_row :if={@payment_method == "cash"} label="Change" value={format_price(@change_due)} />
              <.receipt_row
                :if={@payment_method == "credit"}
                label="Jadi utang"
                value={format_price(Decimal.max(Decimal.sub(@total, to_dec(@down_payment)), 0))}
              />
            </dl>

            <p class="offline-only mt-4 rounded-md3-md bg-warning-container p-3 text-body-md text-on-warning-container">
              Keranjang aman di tablet ini. Tunggu tersambung sebelum menerima pembayaran.
            </p>

            <div class="mt-4">
              <.md_button
                type="button"
                phx-click="review_checkout"
                disabled={not @can_checkout}
                class="offline-lock !h-14 w-full"
              >
                Complete sale
              </.md_button>
            </div>

            <%!-- Tunda: put the cart aside to serve the next customer. --%>
            <form :if={@cart != []} id="hold-form" phx-submit="hold" class="mt-3 flex items-end gap-2">
              <div class="min-w-0 flex-1">
                <.md_text_field name="note" maxlength="60" placeholder="Catatan (opsional)" autocomplete="off" />
              </div>
              <.md_button variant="outlined" type="submit" class="offline-lock">Tunda</.md_button>
            </form>
          </div>
        </.md_sheet>

        <%!-- Phones and portrait tablets: the cart at a glance, pinned to the bottom. --%>
        <div class="cart-bar !min-h-[80px] !border-t-0 !bg-surface-container shadow-elev-2 lg:hidden md:landscape:hidden">
          <div class="min-w-0 flex-1">
            <p class="text-body-sm text-on-surface-variant">{cart_units(@cart)} item</p>
            <p class="truncate text-title-lg">{format_price(@total)}</p>
          </div>
          <.md_button type="button" phx-click="toggle_cart" disabled={@cart == []}>
            {if @cart_open, do: "Tutup", else: "Bayar"}
          </.md_button>
        </div>
      </div>
    </div>

    <OptionPicker.option_picker
      :if={@picker && @shift}
      picker={@picker}
      price={picker_price(@picker, @promotions)}
    />

    <.md_dialog :if={@confirming_sale} id="confirm-sale" show on_cancel={JS.push("cancel_checkout")}>
      <:title>Konfirmasi penjualan</:title>
      <p class="mt-1 text-body-md text-on-surface-variant">Periksa barang dan pembayaran sebelum melanjutkan.</p>

      <div class="mt-3 max-h-60 overflow-y-auto">
        <table class="w-full text-body-md">
          <tr :for={item <- @priced_cart} class="border-t border-outline-variant">
            <td class="py-2">
              <p class="font-medium">{item.name}</p>
              <.choice item={item} />
              <p class="text-body-sm text-on-surface-variant">{item.quantity} × {format_price(item.unit_price)}</p>
              <p :if={promoted?(item)} class="text-body-sm text-warning">
                {item.promotion_name} −{format_price(item.discount)}
              </p>
            </td>
            <td class="py-2 text-right">{format_price(item.line_total)}</td>
          </tr>
        </table>
      </div>

      <dl class="mt-3 space-y-1 border-t border-outline-variant pt-3 text-body-md">
        <.receipt_row
          :if={Decimal.gt?(@promo_saving, 0)}
          label="Hemat promo"
          value={"−" <> format_price(@promo_saving)}
        />
        <.receipt_row label="Subtotal" value={format_price(@subtotal)} />
        <.spend_row spend={@spend} />
        <.receipt_row :if={Decimal.gt?(to_dec(@discount), 0)} label="Diskon" value={"−" <> format_price(to_dec(@discount))} />
        <.receipt_row :if={Decimal.gt?(to_dec(@tax), 0)} label="Pajak" value={format_price(to_dec(@tax))} />
        <.receipt_row label="Total" value={format_price(@total)} bold />
        <.receipt_row label="Cara bayar" value={payment_method_label(@payment_method)} />
        <div
          :if={@payment_method == "transfer" && transfer_account(assigns)}
          id="confirm-transfer"
          class="rounded-md3-md bg-surface-container px-3 py-2"
        >
          <p class="text-body-sm text-on-surface-variant">Transfer ke {transfer_account(assigns).bank_name}</p>
          <p class="flex items-center gap-1 text-title-lg tabular-nums">
            {transfer_account(assigns).account_number}
            <.md_copy_button value={transfer_account(assigns).account_number} />
          </p>
          <p class="text-body-sm">a.n. {transfer_account(assigns).account_holder}</p>
        </div>
        <.receipt_row :if={@payment_method == "cash"} label="Uang diterima" value={format_price(to_dec(@amount_paid))} />
        <.receipt_row :if={@payment_method == "cash"} label="Kembalian" value={format_price(@change_due)} />
        <%= if @payment_method == "credit" and @credit_customer do %>
          <.receipt_row label="Pelanggan" value={@credit_customer.name} />
          <.receipt_row label="Uang muka" value={format_price(to_dec(@down_payment))} />
          <.receipt_row
            label="Jadi utang"
            value={format_price(Decimal.max(Decimal.sub(@total, to_dec(@down_payment)), 0))}
            bold
          />
          <.receipt_row label="Jatuh tempo" value={@due_date} />
        <% end %>
      </dl>

      <%!-- Batal comes first: the popup focuses it, so a scanner's Enter sells nothing. --%>
      <:actions>
        <.md_button variant="text" type="button" phx-click="cancel_checkout">Batal</.md_button>
        <.md_button
          type="button"
          phx-click="confirm_checkout"
          phx-disable-with="Menyimpan..."
          class="offline-lock"
        >
          Ya, selesaikan
        </.md_button>
      </:actions>
    </.md_dialog>

    <.md_dialog :if={@last_sale} id="receipt-modal" show on_cancel={JS.push("new_sale")}>
      <:title>Transaction complete</:title>
      <p class="text-body-md text-on-surface-variant">Receipt {@last_sale.code}</p>

      <.sale_receipt sale={@last_sale} customer_balance={@last_sale_balance} />

      <:actions>
        <.link
          href={~p"/sales/#{@last_sale.id}/receipt"}
          target="_blank"
          class="md-state inline-flex h-10 items-center rounded-full px-3 text-label-lg text-primary"
        >
          Print receipt
        </.link>
        <.link
          navigate={~p"/sales/#{@last_sale.id}"}
          class="md-state inline-flex h-10 items-center rounded-full px-3 text-label-lg text-warning"
        >
          Koreksi / batalkan
        </.link>
        <.md_button type="button" phx-click="new_sale">New Transaction</.md_button>
      </:actions>
    </.md_dialog>

    <.md_dialog :if={@closing and @summary} id="close-shift-modal" show on_cancel={JS.push("toggle_close")}>
      <:title>Close shift</:title>
      <.md_button
        variant="outlined"
        href={~p"/shifts/#{@shift.id}/print"}
        target="_blank"
        rel="noopener"
        class="mt-3"
      >
        Cetak laporan sementara
      </.md_button>

      <p
        :if={@services_processing > 0}
        class="mt-3 rounded-md3-md bg-warning-container p-3 text-body-md text-on-warning-container"
      >
        Masih ada {@services_processing} layanan berstatus diproses. Tandai hasilnya dulu di
        <.link navigate={~p"/services"} class="font-medium underline">Layanan</.link>.
      </p>

      <p :if={@held_count > 0} class="mt-3 rounded-md3-md bg-warning-container p-3 text-body-md text-on-warning-container">
        Ada {@held_count} keranjang tertunda di toko ini. Keranjang tetap tersimpan.
      </p>

      <.md_card class="mt-4 !bg-surface-container-highest">
        <dl class="space-y-1 text-body-md">
          <div class="flex justify-between"><dt>Opening cash</dt><dd>{format_price(@summary.opening_cash)}</dd></div>
          <div class="flex justify-between"><dt>Transactions</dt><dd>{@summary.transactions}</dd></div>
          <div class="flex justify-between"><dt>Cash sales</dt><dd>{format_price(@summary.cash_total)}</dd></div>
          <div :if={@summary.service_count > 0} class="flex justify-between">
            <dt>Layanan tunai</dt>
            <dd>{format_price(@summary.service_cash_total)}</dd>
          </div>
          <div class="flex justify-between text-on-surface-variant">
            <dt>Non-cash sales (QRIS/kartu/transfer)</dt><dd>{format_price(@summary.noncash_total)}</dd>
          </div>
          <div :if={Decimal.gt?(@summary.credit_total, 0)} class="flex justify-between">
            <dt>Penjualan piutang (uang muka tunai {format_price(@summary.credit_down_payment)})</dt>
            <dd>{format_price(@summary.credit_total)}</dd>
          </div>
          <div
            :if={Decimal.gt?(Decimal.add(@summary.payments_cash, @summary.payments_noncash), 0)}
            class="flex justify-between"
          >
            <dt>Pelunasan piutang (non-tunai {format_price(@summary.payments_noncash)})</dt>
            <dd>tunai {format_price(@summary.payments_cash)}</dd>
          </div>
          <div :if={not Decimal.equal?(@summary.cash_in, Decimal.new(0))} class="flex justify-between text-primary">
            <dt>Cash in (setoran/tambah modal)</dt><dd>+{format_price(@summary.cash_in)}</dd>
          </div>
          <div :if={not Decimal.equal?(@summary.cash_out, Decimal.new(0))} class="flex justify-between text-error">
            <dt>Cash out (pengeluaran/bayar konsinyasi)</dt><dd>−{format_price(@summary.cash_out)}</dd>
          </div>
          <div class="flex justify-between border-t border-outline-variant pt-1 font-medium">
            <dt>Expected cash</dt>
            <dd>{format_price(@summary.expected_cash)}</dd>
          </div>
        </dl>
      </.md_card>

      <form phx-change="close_change" phx-submit="close_shift" class="mt-4 space-y-3">
        <.md_text_field
          id="counted-cash-input"
          name="counted_cash"
          value={if @counted_unclear, do: @counted_unclear.typed, else: AmountInput.show(@counted_cash)}
          errors={if @counted_unclear, do: [@counted_unclear.message], else: []}
          label="Counted cash (hitung fisik)"
          phx-hook="MoneyInput"
          data-strict
          inputmode="numeric"
          required
        />

        <div class="flex justify-between text-body-md font-medium">
          <span>Variance</span>
          <span class={variance_class(@counted_cash, @summary)}>
            {format_price(preview_variance(@counted_cash, @summary))}
          </span>
        </div>

        <.md_text_field name="note" value={@close_note} label="Note (optional)" />

        <.md_button variant="danger" class="w-full">Close shift</.md_button>
      </form>
    </.md_dialog>

    <.md_dialog :if={@movement_open and @shift} id="movement-modal" show on_cancel={JS.push("toggle_movement")}>
      <:title>Catat kas laci</:title>
      <p class="mt-1 text-body-md text-on-surface-variant">
        Uang masuk/keluar laci di tengah shift (setoran, pengeluaran, bayar konsinyasi).
      </p>

      <form phx-change="movement_change" phx-submit="save_movement" class="mt-4 space-y-3">
        <.md_text_field
          type="select"
          name="category"
          label="Tipe"
          value={@mv_category}
          options={Enum.map(movement_category_options(), fn {value, label} -> {label, value} end)}
        />

        <.md_text_field
          :if={@mv_category == "consignment_payment"}
          type="select"
          name="supplier_id"
          label="Supplier"
          value={@mv_supplier_id}
          prompt="— pilih supplier —"
          options={Enum.map(@supplier_options, fn {name, id} -> {name, to_string(id)} end)}
        />

        <.md_text_field
          id="movement-amount-input"
          name="amount"
          value={@mv_amount}
          label="Jumlah"
          phx-hook="MoneyInput"
          data-strict
          phx-update="ignore"
          inputmode="numeric"
          placeholder="0"
          required
        />

        <.md_text_field name="note" value={@mv_note} label="Catatan (opsional)" />

        <.md_button class="w-full">Simpan</.md_button>
      </form>
    </.md_dialog>
    """
  end

  defp preview_variance(counted, %{expected_cash: expected}) do
    Decimal.sub(to_dec(counted), expected)
  end

  defp preview_variance(_counted, _summary), do: Decimal.new(0)

  defp variance_class(counted, summary) do
    v = preview_variance(counted, summary)

    cond do
      Decimal.equal?(v, Decimal.new(0)) -> "text-gray-600"
      Decimal.negative?(v) -> "text-red-600"
      true -> "text-green-600"
    end
  end

  attr :spend, :map, required: true

  # What a minimum spend took off, by the promotion's name.
  defp spend_row(assigns) do
    ~H"""
    <.receipt_row
      :if={@spend.promotion_id}
      label={@spend.promotion_name}
      value={"−" <> format_price(@spend.spend_discount)}
    />
    """
  end

  attr :label, :string, required: true
  attr :value, :string, required: true
  attr :bold, :boolean, default: false

  defp receipt_row(assigns) do
    ~H"""
    <div class={["flex justify-between gap-4", @bold && "font-semibold"]}>
      <dt class="min-w-0 break-words">{@label}</dt>
      <dd class="shrink-0">{@value}</dd>
    </div>
    """
  end
end
