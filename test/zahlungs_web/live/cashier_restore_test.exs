defmodule ZahlungsWeb.CashierRestoreTest do
  @moduledoc """
  A cart brought back from the tablet's copy (`restore_cart`), as the hook
  sends it when the screen is new: after a reload or a lost connection.
  """
  # Not async: tables are written (see ZahlungsWeb.CashierTableOrdersTest).
  use ZahlungsWeb.ConnCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.CatalogFixtures
  import Zahlungs.CustomersFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Accounts, Catalog, MenuOptions, Sales, Shifts, TableOrders, Tables}
  alias ZahlungsWeb.CashierLive

  setup do
    user = user_on_shift_fixture()
    a = product_fixture(name: "Molto", price: Decimal.new("1000"), stock: 10)
    b = product_fixture(name: "Rinso", price: Decimal.new("2000"), stock: 10)
    %{user: user, a: a, b: b}
  end

  defp saved(socket), do: for({"cart_saved", copy} <- pushed_events(socket), do: copy)
  defp hello(socket), do: event(socket, "restore_cart", %{"cart" => nil})
  defp scan(socket, product), do: event(socket, "scan", %{"q" => product.sku})
  defp paid(socket, amount), do: event(socket, "set_amount_paid", %{"value" => amount})
  defp pay(socket), do: socket |> event("review_checkout") |> event("confirm_checkout")

  # What the tablet stored last, as it comes back: through JSON.
  defp copy_of(socket),
    do: socket |> saved() |> List.last() |> Jason.encode!() |> Jason.decode!()

  # A new screen of the user, given the copy.
  defp restore(user, copy, opts \\ []),
    do: CashierLive |> mount_live(user, opts) |> event("restore_cart", %{"cart" => copy})

  # The cart as the database has it, sent by a screen that then went away.
  defp screen(user), do: CashierLive |> mount_live(user) |> hello()

  defp lines(socket), do: Enum.map(socket.assigns.cart, &{&1.product_id, &1.quantity})

  test "brings back the items, the amounts, the method and the key", ctx do
    before =
      ctx.user
      |> screen()
      |> scan(ctx.a)
      |> scan(ctx.a)
      |> scan(ctx.b)
      |> event("payment", %{"discount" => "1.500", "tax" => "200"})
      |> paid("10000")

    copy = copy_of(before)
    socket = restore(ctx.user, copy)

    assert lines(socket) == [{ctx.a.id, 2}, {ctx.b.id, 1}]

    for key <- [:cart_key, :discount, :tax, :amount_paid, :payment_method, :total, :can_checkout],
        do: assert(socket.assigns[key] == before.assigns[key], inspect(key))

    assert flash(socket, :info) == "Keranjang dipulihkan."
    assert {"set_amount_paid_input", %{value: "10000"}} in pushed_events(socket)
    assert copy_of(socket) == copy
  end

  test "a method other than cash comes back", ctx do
    copy =
      ctx.user |> screen() |> scan(ctx.a) |> event("set_payment_method", %{"method" => "qris"})

    assert restore(ctx.user, copy_of(copy)).assigns.payment_method == "qris"

    take_only([])
    socket = restore(ctx.user, copy_of(copy))
    assert socket.assigns.payment_method == "cash"
    assert lines(socket) == [{ctx.a.id, 1}]
  end

  test "the transfer account picked comes back, unless it was turned off", ctx do
    _one = transfer_account_fixture()
    two = transfer_account_fixture()

    copy =
      ctx.user
      |> screen()
      |> scan(ctx.a)
      |> event("set_payment_method", %{"method" => "transfer"})
      |> event("set_transfer_account", %{"id" => two.id})
      |> copy_of()

    socket = restore(ctx.user, copy)
    assert socket.assigns.transfer_account_id == two.id
    assert socket.assigns.can_checkout

    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    # Two others stay, so none is picked by itself.
    _third = transfer_account_fixture()
    {:ok, _} = Zahlungs.TransferAccounts.set_active(admin, two, false)
    socket = restore(ctx.user, copy)
    assert socket.assigns.transfer_account_id == nil
  end

  test "a credit sale's customer, down payment and due date come back", ctx do
    customer = customer_fixture()

    copy =
      ctx.user
      |> screen()
      |> scan(ctx.a)
      |> event("set_payment_method", %{"method" => "credit"})
      |> event("credit_pick", %{"id" => customer.id})
      |> event("credit_fields", %{"down_payment" => "300", "due_date" => "2099-01-31"})
      |> copy_of()

    socket = restore(ctx.user, copy)
    assert socket.assigns.credit_customer.id == customer.id
    assert %{down_payment: "300", due_date: "2099-01-31"} = socket.assigns
    assert socket.assigns.can_checkout

    # An id that isn't one of the organization's customers.
    socket = restore(ctx.user, %{copy | "customer_id" => customer.id + 1_000_000})
    assert socket.assigns.credit_customer == nil
    assert lines(socket) == [{ctx.a.id, 1}]
  end

  test "uses today's price, drops what can't be sold and caps quantities", ctx do
    c = product_fixture(name: "Pantene", stock: 5)
    d = product_fixture(name: "Hapus", stock: 5)
    e = product_fixture(name: "Kosong", stock: 5)

    copy =
      ctx.user
      |> screen()
      |> scan(ctx.a)
      |> then(&Enum.reduce(1..3, &1, fn _, socket -> scan(socket, ctx.b) end))
      |> scan(c)
      |> scan(d)
      |> scan(e)
      |> copy_of()

    {:ok, _} = Catalog.update_product(store_scope(), ctx.a, %{price: "1500"})
    {:ok, _} = Catalog.update_product(store_scope(), ctx.b, %{stock: 1})
    {:ok, _} = Catalog.update_product(store_scope(), c, %{active: false})
    {:ok, _} = Catalog.delete_product(d)
    {:ok, _} = Catalog.update_product(store_scope(), e, %{stock: 0})

    socket = restore(ctx.user, copy)

    assert lines(socket) == [{ctx.a.id, 1}, {ctx.b.id, 1}]
    assert Decimal.equal?(socket.assigns.subtotal, Decimal.new("3500"))

    assert flash(socket, :info) ==
             "Keranjang dipulihkan. Harga Molto berubah. Jumlah Rinso dikurangi ke 1 (sisa stok). " <>
               "Pantene dihapus: tidak dijual lagi. Kosong dihapus: stok habis. " <>
               "Barang yang sudah dihapus dari katalog dikeluarkan."

    assert length(copy_of(socket)["items"]) == 2
  end

  test "nothing left to restore", ctx do
    copy = ctx.user |> screen() |> scan(ctx.a) |> paid("5000") |> copy_of()
    {:ok, _} = Catalog.update_product(store_scope(), ctx.a, %{active: false})

    socket = restore(ctx.user, copy)

    assert socket.assigns.cart == []
    assert socket.assigns.amount_paid == ""

    assert flash(socket, :error) ==
             "Keranjang tidak bisa dipulihkan. Molto dihapus: tidak dijual lagi."

    assert %{items: []} = List.last(saved(socket))
  end

  test "a key already recorded shows that sale", ctx do
    # Its last unit: a rebuilt cart would come back empty.
    {:ok, _} = Catalog.update_product(store_scope(), ctx.a, %{stock: 1})
    before = ctx.user |> screen() |> scan(ctx.a) |> paid("1000")
    copy = copy_of(before)
    sale = pay(before).assigns.last_sale

    socket = restore(ctx.user, copy)

    assert socket.assigns.last_sale.id == sale.id
    assert socket.assigns.cart == []
    assert socket.assigns.cart_key != copy["key"]

    assert flash(socket, :info) ==
             "Penjualan #{sale.code} sudah tercatat. Jangan terima pembayaran lagi."

    assert %{items: []} = List.last(saved(socket))
    assert html(socket) =~ sale.code
    assert stock_of(ctx.a) == 0
  end

  test "a key recorded with other contents: the cart comes back as another one", ctx do
    before = ctx.user |> screen() |> scan(ctx.a) |> paid("1000")
    restored = before |> copy_of() |> then(&restore(ctx.user, &1)) |> scan(ctx.b)
    sale = pay(before).assigns.last_sale

    socket = restore(ctx.user, copy_of(restored))

    assert lines(socket) == [{ctx.a.id, 1}, {ctx.b.id, 1}]
    assert socket.assigns.last_sale == nil
    assert socket.assigns.cart_key != restored.assigns.cart_key

    assert flash(socket, :error) ==
             "Penjualan #{sale.code} sudah tercatat dari keranjang ini dengan isi berbeda. " <>
               "Periksa struknya sebelum menerima pembayaran."
  end

  test "a restored cart that was recorded meanwhile is still sold once", ctx do
    before = ctx.user |> screen() |> scan(ctx.a) |> paid("1000")
    restored = restore(ctx.user, copy_of(before))

    # The first click was still on its way when the tablet came back.
    sale = pay(before).assigns.last_sale
    socket = pay(restored)

    assert socket.assigns.last_sale.id == sale.id
    assert stock_of(ctx.a) == 9
  end

  test "a copy from an earlier shift is dropped", ctx do
    copy = ctx.user |> screen() |> scan(ctx.a) |> copy_of()
    {:ok, _} = Shifts.close_shift(Shifts.current_shift(ctx.user), "0", "")
    shift_fixture(ctx.user)

    socket = restore(ctx.user, copy)

    assert socket.assigns.cart == []
    assert flash(socket, :info) == nil
    assert [%{items: []}] = saved(socket)
  end

  test "ignored without a shift, for another cashier, malformed, or with a cart on the screen",
       ctx do
    copy = ctx.user |> screen() |> scan(ctx.a) |> copy_of()

    assert restore(user_fixture(), copy).assigns.cart == []
    assert restore(user_on_shift_fixture(), copy).assigns.cart == []
    assert restore(ctx.user, %{"v" => 9}).assigns.cart == []
    assert restore(ctx.user, "x").assigns.cart == []

    busy = ctx.user |> screen() |> scan(ctx.b) |> event("restore_cart", %{"cart" => copy})
    assert lines(busy) == [{ctx.b.id, 1}]
    assert flash(busy, :info) == nil
  end

  test "a copy that can't be read is taken off the tablet", ctx do
    assert [%{items: []}] = saved(restore(ctx.user, %{"v" => 9}))
  end

  test "a key that isn't a UUID is replaced", ctx do
    copy = ctx.user |> screen() |> scan(ctx.a) |> copy_of()
    socket = restore(ctx.user, %{copy | "key" => "bukan-uuid"})

    assert lines(socket) == [{ctx.a.id, 1}]
    assert {:ok, _} = Ecto.UUID.cast(socket.assigns.cart_key)
  end

  test "uses the shift's store, not the one in the navbar", ctx do
    {:ok, admin} = Accounts.set_user_role(ctx.user, "admin")
    copy = admin |> screen() |> then(&Enum.reduce(1..5, &1, fn _, s -> scan(s, ctx.a) end))
    {:ok, _} = Catalog.update_product(store_scope(), ctx.a, %{stock: 2})
    {:ok, _} = Catalog.update_product(store_scope(store_fixture()), ctx.a, %{stock: 50})

    assert lines(restore(admin, copy_of(copy), store: "all")) == [{ctx.a.id, 2}]
  end

  describe "in a coffee store" do
    setup do
      store = coffee_store_fixture()
      cashier = user_on_shift_fixture(%{store_id: store.id})
      {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
      kopi = menu_fixture(%{name: "Es Kopi Susu", price: Decimal.new(18_000)})

      extra =
        option_group_fixture(
          name: "Tambahan",
          kind: "many",
          options: [{"Extra shot", 6000, 2500}, {"Oat milk", 8000, 5000}],
          products: [kopi]
        )

      %{store: store, cashier: cashier, admin: admin, kopi: kopi, extra: extra}
    end

    defp with_options(ctx) do
      ids = Enum.map(ctx.extra.options, &"#{&1.id}")

      ctx.cashier
      |> screen()
      |> event("add", %{"id" => ctx.kopi.id})
      |> event("pick_submit", %{"pick" => %{"#{ctx.extra.id}" => ids}, "note" => "es sedikit"})
    end

    test "options and the note come back", ctx do
      socket = restore(ctx.cashier, copy_of(with_options(ctx)))

      assert [%{quantity: 1, note: "es sedikit"} = line] = socket.assigns.cart
      assert Enum.map(line.options, & &1.name) == ["Extra shot", "Oat milk"]
      assert Decimal.equal?(line.unit_price, Decimal.new(32_000))
      assert flash(socket, :info) == "Keranjang dipulihkan."
    end

    test "a recorded cart with options and a note is known as the same one", ctx do
      before = ctx |> with_options() |> paid("32000")
      copy = copy_of(before)
      sale = pay(before).assigns.last_sale

      assert restore(ctx.cashier, copy).assigns.last_sale.id == sale.id
    end

    test "an option sold out meanwhile is named", ctx do
      copy = copy_of(with_options(ctx))
      [_shot, oat] = ctx.extra.options
      :ok = MenuOptions.set_available(ctx.admin, oat.id, false)

      socket = restore(ctx.cashier, copy)

      assert [%{options: [%{name: "Extra shot"}]}] = socket.assigns.cart

      assert flash(socket, :info) ==
               "Keranjang dipulihkan. Pilihan Es Kopi Susu berubah. Periksa lagi."
    end

    test "a table's order comes back with its cart while it is still this cashier's", ctx do
      {:ok, _} = Tables.set_count(ctx.admin, ctx.store, 1)
      [table] = Tables.list(ctx.store)
      {:ok, order} = TableOrders.place(table.token, "Budi", %{"#{ctx.kopi.id}" => 2})

      copy =
        ctx.cashier |> screen() |> event("take_table_order", %{"id" => order.id}) |> copy_of()

      socket = restore(ctx.cashier, copy)
      assert lines(socket) == [{ctx.kopi.id, 2}]
      assert socket.assigns.table_order.id == order.id

      sale = socket |> paid("36000") |> pay() |> then(& &1.assigns.last_sale)
      assert sale.order_name == "Budi"
      assert {:error, {:already_recorded, _}} = again(ctx.cashier, copy)
    end

    # The same cart sent once more, whatever became of its table order.
    defp again(user, copy) do
      [[product_id, quantity | _]] = copy["items"]

      Sales.create_sale(user, [%{product_id: product_id, quantity: quantity}], %{
        amount_paid: "36000",
        client_ref: copy["key"],
        table_order_id: copy["table_order_id"]
      })
    end

    test "a table's order paid without an item added later lets go of that order", ctx do
      {:ok, _} = Tables.set_count(ctx.admin, ctx.store, 1)
      [table] = Tables.list(ctx.store)

      {:ok, order} = TableOrders.place(table.token, "Budi", %{"#{ctx.kopi.id}" => 1})

      before =
        ctx.cashier
        |> screen()
        |> event("take_table_order", %{"id" => order.id})
        |> paid("50000")

      restored = restore(ctx.cashier, copy_of(before))
      line = hd(restored.assigns.cart)
      added = restored |> event("inc", %{"id" => line.id})
      sale = pay(before).assigns.last_sale

      socket = pay(added)

      assert flash(socket, :error) =~ "Penjualan #{sale.code} sudah tercatat dari keranjang ini"
      assert [%{quantity: 2}] = socket.assigns.cart
      assert socket.assigns.table_order == nil

      assert [%{quantity: 2}] = restore(ctx.cashier, copy_of(added)).assigns.cart
    end

    test "a table's order another cashier has now empties the cart", ctx do
      {:ok, _} = Tables.set_count(ctx.admin, ctx.store, 1)
      [table] = Tables.list(ctx.store)
      {:ok, order} = TableOrders.place(table.token, "Budi", %{"#{ctx.kopi.id}" => 2})

      copy =
        ctx.cashier |> screen() |> event("take_table_order", %{"id" => order.id}) |> copy_of()

      TableOrders.release(ctx.cashier, order.id)
      other = user_on_shift_fixture(%{store_id: ctx.store.id})
      {:ok, _} = TableOrders.take(other, order.id)

      socket = restore(ctx.cashier, copy)

      assert socket.assigns.cart == []
      assert socket.assigns.table_order == nil
      assert flash(socket, :error) == "Pesanan meja ini sudah diproses di kasir lain."
      assert %{items: []} = List.last(saved(socket))
    end
  end
end
