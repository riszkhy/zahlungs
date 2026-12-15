defmodule Zahlungs.TableOrdersTest do
  use Zahlungs.DataCase, async: true

  import Zahlungs.AccountsFixtures
  import Zahlungs.CatalogFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{Tables, TableOrders}

  setup do
    {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
    store = coffee_store_fixture(%{name: "Kedai Contoh"})
    {:ok, _} = Tables.set_count(admin, store, 3)
    [one, two, _] = Tables.list(store)
    cashier = user_on_shift_fixture(%{store_id: store.id})

    menu =
      product_fixture(%{kind: "menu", stock: 0, name: "Kopi Susu", price: Decimal.new("18000")})

    %{admin: admin, store: store, one: one, two: two, cashier: cashier, menu: menu}
  end

  describe "place/3" do
    test "places a new order with the table and the names copied", ctx do
      TableOrders.subscribe(ctx.store.id)

      assert {:ok, order} =
               TableOrders.place(ctx.two.token, "  Budi ", %{"#{ctx.menu.id}" => "2"})

      assert order.status == "new"
      assert order.table_number == 2
      assert order.customer_name == "Budi"
      assert order.store_id == ctx.store.id
      assert [%{name: "Kopi Susu", quantity: 2, product_id: pid}] = order.items
      assert pid == ctx.menu.id
      assert_receive {:table_orders_changed, store_id}
      assert store_id == ctx.store.id
    end

    test "lines of 0 or blank are left out; nothing left is :empty", ctx do
      other = product_fixture(%{kind: "menu", stock: 0})

      assert {:ok, %{items: [_]}} =
               TableOrders.place(ctx.one.token, "Budi", %{
                 "#{ctx.menu.id}" => "1",
                 "#{other.id}" => "0"
               })

      assert TableOrders.place(ctx.one.token, "Budi", %{"#{ctx.menu.id}" => ""}) ==
               {:error, :empty}
    end

    test "the store must have an open shift", ctx do
      Zahlungs.Shifts.close_shift(Zahlungs.Shifts.current_shift(ctx.cashier), "0")

      assert TableOrders.place(ctx.one.token, "Budi", %{"#{ctx.menu.id}" => 1}) ==
               {:error, :closed}
    end

    test "a name is required, at most 40 characters", ctx do
      lines = %{"#{ctx.menu.id}" => 1}
      assert TableOrders.place(ctx.one.token, "  ", lines) == {:error, :name_required}

      assert TableOrders.place(ctx.one.token, String.duplicate("a", 41), lines) ==
               {:error, :name_required}

      assert {:ok, _} = TableOrders.place(ctx.one.token, String.duplicate("a", 40), lines)
    end

    test "only this organization's active menu items", ctx do
      goods = product_fixture()
      inactive = product_fixture(%{kind: "menu", stock: 0, active: false})

      theirs =
        in_org(organization_fixture(), fn ->
          scope = Zahlungs.Scope.for_store(store_fixture())

          {:ok, p} =
            Zahlungs.Catalog.create_product(scope, %{
              sku: "X#{System.unique_integer([:positive])}",
              name: "Teh",
              price: "5000",
              kind: "menu"
            })

          p
        end)

      for product <- [goods, inactive, theirs] do
        assert TableOrders.place(ctx.one.token, "Budi", %{"#{product.id}" => 1}) ==
                 {:error, :not_on_menu}
      end

      assert TableOrders.place(ctx.one.token, "Budi", %{"999999999999" => 1}) ==
               {:error, :not_on_menu}

      assert TableOrders.place(ctx.one.token, "Budi", %{"abc" => 1}) == {:error, :not_on_menu}
    end

    test "quantities are 1..20, at most 20 lines", ctx do
      for q <- [21, "-1", "x", 1.5] do
        assert TableOrders.place(ctx.one.token, "Budi", %{"#{ctx.menu.id}" => q}) ==
                 {:error, :invalid_quantity}
      end

      lines = Map.new(1..21, fn _ -> {"#{product_fixture(%{kind: "menu", stock: 0}).id}", 1} end)
      assert TableOrders.place(ctx.one.token, "Budi", lines) == {:error, :too_many_lines}
    end

    test "at most 5 waiting orders per table", ctx do
      lines = %{"#{ctx.menu.id}" => 1}
      for _ <- 1..5, do: assert({:ok, _} = TableOrders.place(ctx.one.token, "Budi", lines))
      assert TableOrders.place(ctx.one.token, "Budi", lines) == {:error, :too_many_waiting}
      assert {:ok, _} = TableOrders.place(ctx.two.token, "Budi", lines)
    end

    test "a hidden table's or unknown token is :invalid", ctx do
      {:ok, _} = Tables.set_count(ctx.admin, ctx.store, 1)
      lines = %{"#{ctx.menu.id}" => 1}
      assert TableOrders.place(ctx.two.token, "Budi", lines) == {:error, :invalid}
      assert TableOrders.place("nope", "Budi", lines) == {:error, :invalid}
    end
  end

  describe "menu/1" do
    test "active menu items with today's promotion price", ctx do
      goods = product_fixture()

      Zahlungs.PromotionsFixtures.promotion_fixture(%{product_ids: [ctx.menu.id], value: "10"})

      menu = TableOrders.menu(ctx.store)
      ids = Enum.map(menu, & &1.product.id)
      assert ctx.menu.id in ids
      refute goods.id in ids

      kopi = Enum.find(menu, &(&1.product.id == ctx.menu.id))
      assert Decimal.equal?(kopi.price, Decimal.new("16200"))
    end
  end
end
