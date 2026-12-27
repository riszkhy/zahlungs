defmodule Zahlungs.SalesOptionsTest do
  @moduledoc "Selling menu items with options and a note."
  use Zahlungs.DataCase, async: true

  import Zahlungs.AccountsFixtures
  import Zahlungs.CatalogFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{Accounts, Catalog, LocalTime, MenuOptions, Promotions, Repo, Sales}

  setup do
    store = coffee_store_fixture()
    cashier = user_on_shift_fixture(%{store_id: store.id})
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")

    kopi =
      menu_fixture(%{name: "Es Kopi Susu", price: d(18_000), purchase_price: d(7000)})

    size = option_group_fixture(name: "Ukuran", products: [kopi])

    extra =
      option_group_fixture(
        name: "Tambahan",
        kind: "many",
        options: [{"Extra shot", 6000, 2500}, {"Oat milk", 8000, 5000}],
        products: [kopi]
      )

    %{
      store: store,
      cashier: cashier,
      admin: admin,
      kopi: kopi,
      size: size,
      extra: extra,
      regular: option_id(size, "Reguler"),
      large: option_id(size, "Besar"),
      shot: option_id(extra, "Extra shot")
    }
  end

  defp d(n), do: Decimal.new(n)

  defp line(ctx, option_ids, quantity \\ 1, note \\ nil),
    do: %{product_id: ctx.kopi.id, quantity: quantity, option_ids: option_ids, note: note}

  defp sell(ctx, cart), do: Sales.create_sale(ctx.cashier, cart, %{amount_paid: "10000000"})

  defp money(decimal), do: Decimal.to_integer(Decimal.normalize(decimal))

  defp promote(ctx, attrs) do
    today = LocalTime.today(ctx.store)

    {:ok, _} =
      Promotions.create_promotion(
        ctx.admin,
        Map.merge(
          %{name: "Promo", starts_on: today, ends_on: today, product_ids: [ctx.kopi.id]},
          attrs
        )
      )
  end

  test "price and cost include the options, which are copied with the note", ctx do
    assert {:ok, sale} = sell(ctx, [line(ctx, [ctx.shot, ctx.large], 2, " es sedikit ")])

    assert [item] = sale.items
    assert money(item.unit_price) == 29_000
    assert money(item.purchase_price) == 11_500
    assert money(item.line_total) == 58_000
    assert money(sale.total) == 58_000
    assert item.note == "es sedikit"
    refute item.stocked

    assert [
             %{group_name: "Ukuran", name: "Besar", price: p1, cost: c1},
             %{group_name: "Tambahan", name: "Extra shot", price: p2, cost: c2}
           ] = item.options

    assert Enum.map([p1, c1, p2, c2], &money/1) == [5000, 2000, 6000, 2500]
    assert [%{options: [_, _]}] = Sales.get_sale!(scope(ctx.cashier), sale.id).items
  end

  test "a percent promotion covers the options", ctx do
    promote(ctx, %{kind: "percent", value: "10"})
    {:ok, sale} = sell(ctx, [line(ctx, [ctx.large, ctx.shot], 2), line(ctx, [ctx.regular])])

    assert [{58_000 - 5800, 5800}, {18_000 - 1800, 1800}] ==
             Enum.map(sale.items, &{money(&1.line_total), money(&1.discount)})
  end

  test "a rupiah promotion takes the same off whatever is chosen", ctx do
    promote(ctx, %{kind: "amount", value: "2000"})
    {:ok, sale} = sell(ctx, [line(ctx, [ctx.large, ctx.shot], 2), line(ctx, [ctx.regular])])
    assert Enum.map(sale.items, &money(&1.discount)) == [4000, 2000]
  end

  test "buy 2 get 1 counts every choice; the free one is free with its options", ctx do
    promote(ctx, %{kind: "buy_get", buy_quantity: 2, free_quantity: 1})

    # 18.000 plain, 24.000 with an extra shot.
    assert {:ok, sale} =
             sell(ctx, [line(ctx, [ctx.regular, ctx.shot], 2), line(ctx, [ctx.regular])])

    assert money(sale.total) == 48_000

    assert {:ok, sale} = sell(ctx, [line(ctx, [ctx.regular, ctx.shot], 3)])
    assert [item] = sale.items
    assert money(item.discount) == 24_000
    assert money(sale.total) == 48_000
  end

  test "the same choice is one line, another choice or note is another", ctx do
    {:ok, sale} =
      sell(ctx, [
        line(ctx, [ctx.large, ctx.shot]),
        line(ctx, [ctx.regular]),
        line(ctx, [ctx.shot, ctx.large], 2, "  "),
        line(ctx, [ctx.regular], 1, "tanpa es")
      ])

    assert [{3, nil, 2}, {1, nil, 1}, {1, "tanpa es", 1}] ==
             Enum.map(sale.items, &{&1.quantity, &1.note, length(&1.options)})

    assert money(sale.total) == 3 * 29_000 + 2 * 18_000
  end

  test "goods asked for twice are one line and one stock change", ctx do
    goods = product_fixture(%{price: d(1000), stock: 0})
    {:ok, _} = Catalog.update_product(store_scope(ctx.store), goods, %{stock: 5})

    twice = [
      %{product_id: goods.id, quantity: 2},
      %{product_id: goods.id, quantity: 3, note: "x"}
    ]

    assert {:ok, sale} = sell(ctx, twice ++ [line(ctx, [ctx.regular])])
    assert [%{note: nil, stocked: true}] = Enum.filter(sale.items, &(&1.quantity == 5))
    assert stock_of(goods, ctx.store) == 0

    assert {:error, {:insufficient_stock, _}} = sell(ctx, twice)
  end

  test "a menu item without options sells as before, with a note if it has one", ctx do
    teh = menu_fixture(%{name: "Teh Tarik", price: d(12_000)})

    assert {:ok, %{items: [%{options: [], note: nil}]}} =
             sell(ctx, [%{product_id: teh.id, quantity: 1}])

    assert {:ok, %{items: [%{options: [], note: "panas"}]}} =
             sell(ctx, [%{product_id: teh.id, quantity: 1, note: "panas"}])
  end

  describe "refused, with nothing recorded" do
    defp refused(ctx, line) do
      result = sell(ctx, [line])
      assert Sales.list_sales(scope(ctx.cashier)) == []
      result
    end

    test "a choice that is missing, not this menu item's, sold out or answered twice", ctx do
      other = option_group_fixture(products: [menu_fixture()])
      changed = {:error, {:options_changed, "Es Kopi Susu"}}

      assert refused(ctx, %{product_id: ctx.kopi.id, quantity: 1}) == changed
      assert refused(ctx, line(ctx, [ctx.shot])) == changed
      assert refused(ctx, line(ctx, [ctx.regular, hd(other.options).id])) == changed
      assert refused(ctx, line(ctx, [ctx.regular, ctx.large])) == changed

      :ok = MenuOptions.set_available(ctx.admin, ctx.shot, false)
      assert refused(ctx, line(ctx, [ctx.regular, ctx.shot])) == changed
    end

    test "another organization's option", ctx do
      theirs =
        in_org(organization_fixture(), fn ->
          store = store_fixture()
          {:ok, admin} = Accounts.set_user_role(user_fixture(store_id: store.id), "admin")

          {:ok, group} =
            MenuOptions.save_group(admin, %MenuOptions.Group{}, %{
              name: "Ukuran",
              options: [%{name: "Reguler"}]
            })

          group
        end)

      assert {:error, {:options_changed, _}} =
               refused(ctx, line(ctx, [ctx.regular, hd(theirs.options).id]))
    end

    test "an option on goods", ctx do
      goods = product_fixture(%{name: "Air Mineral"})

      assert refused(ctx, %{product_id: goods.id, quantity: 1, option_ids: [ctx.regular]}) ==
               {:error, {:options_changed, "Air Mineral"}}
    end

    test "a note of more than 100 characters", ctx do
      note = String.duplicate("a", 101)
      assert refused(ctx, line(ctx, [ctx.regular], 1, note)) == {:error, :note_too_long}
    end

    test "more than 999 on a line; two lines may hold more together", ctx do
      assert refused(ctx, line(ctx, [ctx.regular], 1000)) == {:error, :quantity_too_large}

      cart = [line(ctx, [ctx.regular], 999), line(ctx, [ctx.large], 999)]
      assert {:ok, _} = Sales.create_sale(ctx.cashier, cart, %{amount_paid: "100000000"})
    end

    test "in a retail store the menu item itself is what is refused", ctx do
      cashier = user_on_shift_fixture()

      assert Sales.create_sale(cashier, [line(ctx, [])], %{amount_paid: "100000"}) ==
               {:error, {:not_sold_here, "Es Kopi Susu"}}
    end
  end

  test "once every option of a group is sold out it asks nothing", ctx do
    for option <- ctx.size.options, do: MenuOptions.set_available(ctx.admin, option.id, false)
    assert {:ok, sale} = sell(ctx, [line(ctx, [])])
    assert money(sale.total) == 18_000
  end

  test "a sale stays as it was when its group is changed or deleted", ctx do
    {:ok, sale} = sell(ctx, [line(ctx, [ctx.large])])
    read = fn -> hd(Sales.get_sale!(scope(ctx.cashier), sale.id).items) end

    {:ok, _} =
      MenuOptions.save_group(ctx.admin, ctx.size, %{
        name: "Porsi",
        options: [%{id: ctx.large, name: "Jumbo", price: 9000}]
      })

    assert [%{group_name: "Ukuran", name: "Besar"}] = read.().options

    :ok = MenuOptions.delete_group(ctx.admin, ctx.size.id)
    assert [%{group_name: "Ukuran", name: "Besar"}] = read.().options
    assert money(read.().unit_price) == 23_000
  end

  test "returning and voiding work as before", ctx do
    {:ok, sale} = sell(ctx, [line(ctx, [ctx.large]), line(ctx, [ctx.regular])])
    assert {:ok, %{status: "returned"}} = Sales.return_sale(sale)

    {:ok, sale} = sell(ctx, [line(ctx, [ctx.large])])
    assert {:ok, %{status: "void"}} = Sales.void_sale(sale, ctx.cashier, "salah input")
    refute Repo.get_by(Catalog.ProductStock, product_id: ctx.kopi.id)
  end

  test "reports count the options in sales and in cost, per menu item", ctx do
    {:ok, _} = sell(ctx, [line(ctx, [ctx.large, ctx.shot], 2), line(ctx, [ctx.regular])])
    today = LocalTime.today(ctx.store)
    scope = scope(ctx.cashier)

    report = Sales.sales_report(scope, today, today)
    assert money(report.revenue) == 58_000 + 18_000
    assert money(report.cogs) == 2 * 11_500 + 7000

    assert [top] = Sales.top_products(scope, today, today)
    assert {money(top.quantity), money(top.revenue)} == {3, 76_000}
  end
end
