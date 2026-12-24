defmodule ZahlungsWeb.CashierTableOrdersTest do
  @moduledoc "Table orders on the cashier screen of a coffee store."
  # Not async: writing tables takes gap locks on dining_tables that the
  # sandbox holds until the test ends, which stalls a parallel table test.
  use ZahlungsWeb.ConnCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.CatalogFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Repo, Tables, TableOrders}
  alias Zahlungs.TableOrders.Order
  alias ZahlungsWeb.CashierLive

  setup do
    {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
    store = coffee_store_fixture()
    {:ok, _} = Tables.set_count(admin, store, 2)
    [_, two] = Tables.list(store)
    cashier = user_on_shift_fixture(%{store_id: store.id})

    menu =
      product_fixture(%{kind: "menu", stock: 0, name: "Kopi Susu", price: Decimal.new("18000")})

    {:ok, order} = TableOrders.place(two.token, "Budi", %{"#{menu.id}" => 2})

    %{store: store, cashier: cashier, menu: menu, order: order}
  end

  defp status(order), do: Repo.get!(Order, order.id).status

  defp taken(ctx) do
    CashierLive
    |> mount_live(ctx.cashier)
    |> event("toggle_table_orders")
    |> event("take_table_order", %{"id" => ctx.order.id})
  end

  test "the button counts the waiting orders and the sheet lists them", ctx do
    socket = mount_live(CashierLive, ctx.cashier)
    assert html(socket) =~ "Pesanan meja (1)"

    html = socket |> event("toggle_table_orders") |> html()
    assert html =~ "Meja 2 · Budi"
    assert html =~ "Kopi Susu"
  end

  test "a new order from a table beeps and shows up", ctx do
    socket = mount_live(CashierLive, ctx.cashier)
    [_, two] = Tables.list(ctx.store)
    {:ok, _} = TableOrders.place(two.token, "Sari", %{"#{ctx.menu.id}" => 1})

    socket = info(socket, {:table_orders_changed, ctx.store.id})
    assert pushed_events(socket) == [{"beep", %{type: "ok"}}]
    assert html(socket) =~ "Pesanan meja (2)"

    # A change that adds nothing new (one taken elsewhere) is silent.
    {:ok, _} = TableOrders.take(user_on_shift_fixture(%{store_id: ctx.store.id}), ctx.order.id)
    assert socket |> info({:table_orders_changed, ctx.store.id}) |> html() =~ "Pesanan meja (1)"
  end

  test "Ambil fills the cart and labels it", ctx do
    socket = taken(ctx)

    assert [%{product_id: id, quantity: 2}] = socket.assigns.cart
    assert id == ctx.menu.id
    assert socket.assigns.table_order.id == ctx.order.id
    assert html(socket) =~ "Meja 2 · Budi"
    assert status(ctx.order) == "taken"
  end

  test "a menu item with options starts with the defaults; the cashier completes it", ctx do
    option_group_fixture(name: "Ukuran", products: [ctx.menu])

    sugar =
      option_group_fixture(
        name: "Gula",
        products: [ctx.menu],
        options: [%{name: "Normal", preselected: true}, %{name: "Tanpa"}]
      )

    socket = taken(ctx)

    assert [%{quantity: 2, options: [%{name: "Normal"}], missing: ["Ukuran"]}] =
             socket.assigns.cart

    assert html(socket) =~ "Pilih Ukuran"

    paying = event(socket, "set_amount_paid", %{"value" => "100000"})
    refute paying.assigns.can_checkout
    refute event(paying, "review_checkout").assigns.confirming_sale

    # Changing the only line keeps the order in the cart.
    [%{id: id}] = socket.assigns.cart
    socket = event(socket, "edit_line", %{"id" => id})
    large = Enum.find(Zahlungs.MenuOptions.list_groups(), &(&1.name == "Ukuran"))

    socket =
      event(socket, "pick_submit", %{
        "pick" => %{
          "#{large.id}" => "#{option_id(large, "Besar")}",
          "#{sugar.id}" => "#{option_id(sugar, "Normal")}"
        },
        "scope" => "all"
      })

    assert [%{quantity: 2, missing: []}] = socket.assigns.cart
    assert socket.assigns.table_order.id == ctx.order.id
    assert status(ctx.order) == "taken"
  end

  test "Ambil with something in the cart is refused", ctx do
    socket =
      CashierLive
      |> mount_live(ctx.cashier)
      |> event("add", %{"id" => ctx.menu.id})
      |> event("take_table_order", %{"id" => ctx.order.id})

    assert flash(socket, :error) == "Kosongkan atau tunda keranjang dulu."
    assert status(ctx.order) == "new"
  end

  test "paying makes a sale naming the table and marks the order paid", ctx do
    socket =
      ctx
      |> taken()
      |> event("set_amount_paid", %{"value" => "100000"})
      |> event("review_checkout")
      |> event("confirm_checkout")

    assert socket.assigns.last_sale.table_number == 2
    assert socket.assigns.last_sale.order_name == "Budi"
    assert status(ctx.order) == "paid"
    assert is_nil(socket.assigns.table_order)
  end

  test "Kembalikan, or emptying the cart, puts the order back", ctx do
    socket = ctx |> taken() |> event("release_table_order")
    assert status(ctx.order) == "new"
    assert socket.assigns.cart == []
    assert is_nil(socket.assigns.table_order)

    socket = ctx |> taken() |> event("remove", %{"id" => ctx.menu.id})
    assert status(ctx.order) == "new"
    assert is_nil(socket.assigns.table_order)
  end

  test "Tolak takes it off the list", ctx do
    socket =
      CashierLive
      |> mount_live(ctx.cashier)
      |> event("toggle_table_orders")
      |> event("reject_table_order", %{"id" => "#{ctx.order.id}"})

    assert status(ctx.order) == "rejected"
    assert socket.assigns.table_orders == []
  end

  test "a table order can't be put aside (Tunda)", ctx do
    socket = ctx |> taken() |> event("hold", %{"note" => ""})
    assert flash(socket, :error) == "Kembalikan pesanan meja ke antrean dulu."
    assert status(ctx.order) == "taken"
  end

  test "paid elsewhere meanwhile: refused and the cart is emptied", ctx do
    socket =
      ctx
      |> taken()
      |> event("set_amount_paid", %{"value" => "100000"})
      |> event("review_checkout")

    TableOrders.release(ctx.cashier, ctx.order.id)
    {:ok, _} = TableOrders.take(user_on_shift_fixture(%{store_id: ctx.store.id}), ctx.order.id)

    socket = event(socket, "confirm_checkout")
    assert flash(socket, :error) == "Pesanan meja ini sudah diproses di kasir lain."
    assert socket.assigns.cart == []
    assert is_nil(socket.assigns.table_order)
  end

  test "closing the shift drops the table order from the screen", ctx do
    socket =
      ctx
      |> taken()
      |> event("toggle_table_orders")
      |> event("close_shift", %{"counted_cash" => "0", "note" => ""})

    assert is_nil(socket.assigns.shift)
    assert is_nil(socket.assigns.table_order)
    assert socket.assigns.cart == []
    assert socket.assigns.table_orders == []
    refute socket.assigns.table_orders_open
    assert status(ctx.order) == "cancelled"
  end

  test "a retail store has no table orders button" do
    cashier = user_on_shift_fixture(%{store_id: store_fixture(%{business_type: "retail"}).id})
    refute CashierLive |> mount_live(cashier) |> html() =~ "Pesanan meja"
  end

  test "the receipt of a table sale names the table", %{conn: conn} = ctx do
    {:ok, _} = TableOrders.take(ctx.cashier, ctx.order.id)

    {:ok, sale} =
      Zahlungs.Sales.create_sale(ctx.cashier, [%{product_id: ctx.menu.id, quantity: 2}], %{
        amount_paid: "100000",
        table_order_id: ctx.order.id
      })

    html =
      conn |> log_in_user(ctx.cashier) |> get("/sales/#{sale.id}/receipt") |> html_response(200)

    assert html =~ "Meja 2 · Budi"
  end

  test "?pesanan=1 opens the table orders panel", ctx do
    socket = mount_live(CashierLive, ctx.cashier, params: %{"pesanan" => "1"})
    assert socket.assigns.table_orders_open
    assert html(socket) =~ "Meja 2 · Budi"
  end

  test "?pesanan=1 on a retail store does nothing" do
    socket = mount_live(CashierLive, user_on_shift_fixture(), params: %{"pesanan" => "1"})
    refute socket.assigns.table_orders_open
  end
end
