defmodule ZahlungsWeb.CashierTableOptionsTest do
  @moduledoc "Taking table orders with options and notes on the cashier screen."
  # Not async, as cashier_table_orders_test.exs.
  use ZahlungsWeb.ConnCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.CatalogFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Catalog, MenuOptions, Sales, TableOrders, Tables}
  alias ZahlungsWeb.CashierLive

  setup do
    {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
    store = coffee_store_fixture()
    {:ok, _} = Tables.set_count(admin, store, 1)
    [table] = Tables.list(store)
    cashier = user_on_shift_fixture(%{store_id: store.id})
    kopi = menu_fixture(%{name: "Es Kopi Susu", price: Decimal.new(18_000)})
    size = option_group_fixture(name: "Ukuran", products: [kopi])

    extra =
      option_group_fixture(
        name: "Tambahan",
        kind: "many",
        options: [{"Extra shot", 6000, 2500}, {"Oat milk", 8000, 5000}],
        products: [kopi]
      )

    %{admin: admin, token: table.token, cashier: cashier, kopi: kopi, size: size, extra: extra}
  end

  defp line(ctx, names, quantity, note \\ "") do
    ids = for g <- [ctx.size, ctx.extra], o <- g.options, o.name in names, do: o.id
    %{product_id: ctx.kopi.id, quantity: quantity, option_ids: ids, note: note}
  end

  defp place(ctx, lines) do
    {:ok, order} = TableOrders.place(ctx.token, "Budi", lines)
    order
  end

  defp sold_out(ctx, group, name),
    do: :ok = MenuOptions.set_available(ctx.admin, option_id(group, name), false)

  defp panel(ctx), do: CashierLive |> mount_live(ctx.cashier) |> event("toggle_table_orders")
  defp take(ctx, order), do: ctx |> panel() |> event("take_table_order", %{"id" => order.id})

  defp cart(socket),
    do: Enum.map(socket.assigns.cart, &{&1.quantity, MenuOptions.label(&1.options), &1.note})

  test "the panel lists the options and the note", ctx do
    place(ctx, [line(ctx, ["Besar", "Extra shot"], 2, "es sedikit")])
    html = ctx |> panel() |> html()
    assert html =~ "2× Es Kopi Susu"
    assert html =~ "Besar, Extra shot"
    assert html =~ "Catatan: es sedikit"
  end

  test "Ambil fills a complete cart, and the sale keeps it", ctx do
    order =
      place(ctx, [
        line(ctx, ["Besar", "Extra shot"], 2, "es sedikit"),
        line(ctx, ["Reguler"], 1)
      ])

    socket = take(ctx, order)
    assert cart(socket) == [{2, "Besar, Extra shot", "es sedikit"}, {1, "Reguler", nil}]
    assert Enum.all?(socket.assigns.cart, &(&1.missing == []))
    refute flash(socket, :info)
    refute flash(socket, :error)

    socket =
      socket
      |> event("set_amount_paid", %{"value" => "100000"})
      |> event("review_checkout")
      |> event("confirm_checkout")

    assert socket.assigns.cart == []
    [sale] = Sales.list_sales(Zahlungs.Scope.for_user(ctx.cashier))
    sale = Sales.get_sale!(Zahlungs.Scope.for_user(ctx.cashier), sale.id)
    # 2 x (18.000 + 5.000 + 6.000) + 18.000
    assert Decimal.equal?(sale.total, 76_000)

    assert Enum.sort(Enum.map(sale.items, &{MenuOptions.label(&1.options), &1.note})) == [
             {"Besar, Extra shot", "es sedikit"},
             {"Reguler", nil}
           ]
  end

  test "what sold out since is named; a size is asked for, never replaced", ctx do
    order = place(ctx, [line(ctx, ["Besar", "Oat milk"], 1)])
    sold_out(ctx, ctx.size, "Besar")
    sold_out(ctx, ctx.extra, "Oat milk")

    socket = take(ctx, order)
    assert [%{missing: ["Ukuran"], options: []}] = socket.assigns.cart
    assert flash(socket, :info) == "Es Kopi Susu: Besar, Oat milk sudah tidak ada."
    assert html(socket) =~ "Pilih Ukuran"
  end

  test "a menu item gone and an option gone are both told", ctx do
    teh = menu_fixture(%{name: "Teh Tarik"})

    order =
      place(ctx, [%{product_id: teh.id, quantity: 1}, line(ctx, ["Reguler", "Oat milk"], 1)])

    {:ok, _} = Catalog.set_product_active(teh, false)
    sold_out(ctx, ctx.extra, "Oat milk")

    socket = take(ctx, order)
    assert cart(socket) == [{1, "Reguler", nil}]

    assert flash(socket, :info) ==
             "Sebagian item sudah tidak dijual. Es Kopi Susu: Oat milk sudah tidak ada."
  end

  test "an order from before the group existed starts with its default", ctx do
    teh = menu_fixture(%{name: "Teh Tarik"})
    order = place(ctx, [%{product_id: teh.id, quantity: 2, note: "panas"}])

    option_group_fixture(
      name: "Gula",
      products: [teh],
      options: [%{name: "Normal", preselected: true}, %{name: "Tanpa"}]
    )

    assert ctx |> take(order) |> cart() == [{2, "Normal", "panas"}]
  end

  test "lines that come to the same are one line, and nothing is said to be gone", ctx do
    order = place(ctx, [line(ctx, ["Besar"], 1), line(ctx, ["Besar"], 2)])
    socket = take(ctx, order)
    assert cart(socket) == [{3, "Besar", nil}]
    refute flash(socket, :info)
  end
end
