defmodule Zahlungs.TableOrdersTest do
  # Not async: writing tables takes gap locks on dining_tables that the
  # sandbox holds until the test ends, which stalls a parallel table test.
  use Zahlungs.DataCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.CatalogFixtures
  import Zahlungs.PromotionsFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures

  import Ecto.Query, only: [from: 2]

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

    test "each item by itself: a buy X get Y promotion makes none of them free", ctx do
      teh = menu_fixture(%{name: "Es Teh", price: Decimal.new(8000)})
      buy_get_fixture(1, 1, %{product_ids: [ctx.menu.id, teh.id]})

      prices = Map.new(TableOrders.menu(ctx.store), &{&1.product.id, &1.price})

      assert Decimal.equal?(prices[ctx.menu.id], ctx.menu.price)
      assert Decimal.equal?(prices[teh.id], 8000)
    end

    test "names the buy X get Y offers of an item, each once", ctx do
      [teh, roti] = for name <- ["Es Teh", "Roti"], do: menu_fixture(%{name: name})
      buy_get_fixture(2, 1, %{product_ids: [ctx.menu.id, teh.id]})
      buy_get_fixture(2, 1, %{product_ids: [ctx.menu.id]})
      buy_get_fixture(5, 2, %{product_ids: [ctx.menu.id]})
      promotion_fixture(%{product_ids: [teh.id, roti.id]})

      offers = Map.new(TableOrders.menu(ctx.store), &{&1.product.id, &1.offers})

      assert offers[ctx.menu.id] == ["Beli 2 gratis 1", "Beli 5 gratis 2"]
      assert offers[teh.id] == ["Beli 2 gratis 1"]
      assert offers[roti.id] == []
    end
  end

  describe "taking, paying, rejecting" do
    defp order!(ctx, name \\ "Budi") do
      {:ok, order} = TableOrders.place(ctx.two.token, name, %{"#{ctx.menu.id}" => 2})
      order
    end

    defp colleague(ctx), do: user_on_shift_fixture(%{store_id: ctx.store.id})

    defp pay(user, order, product) do
      Zahlungs.Sales.create_sale(user, [%{product_id: product.id, quantity: 2}], %{
        amount_paid: "100000",
        table_order_id: order.id
      })
    end

    defp status(order), do: Zahlungs.Repo.get!(Zahlungs.TableOrders.Order, order.id).status

    test "list_open: new ones of the shift's store and those this cashier took", ctx do
      first = order!(ctx)
      second = order!(ctx, "Sari")
      other = colleague(ctx)
      {:ok, _} = TableOrders.take(other, second.id)

      assert Enum.map(TableOrders.list_open(ctx.cashier), & &1.id) == [first.id]
      assert ctx.cashier |> TableOrders.list_open() |> hd() |> Map.get(:items) |> length() == 1
      assert Enum.map(TableOrders.list_open(other), & &1.id) == [first.id, second.id]
      assert TableOrders.list_open(user_fixture()) == []
    end

    test "only one cashier gets an order", ctx do
      order = order!(ctx)
      TableOrders.subscribe(ctx.store.id)

      assert {:ok, %{status: "taken", items: [_]}} = TableOrders.take(ctx.cashier, order.id)
      assert_receive {:table_orders_changed, _}
      assert TableOrders.take(colleague(ctx), order.id) == {:error, :not_available}
      assert {:ok, _} = TableOrders.take(ctx.cashier, "#{order.id}")
      assert TableOrders.take(user_fixture(), order.id) == {:error, :no_open_shift}
    end

    test "release puts it back; reject only a new one", ctx do
      order = order!(ctx)
      {:ok, _} = TableOrders.take(ctx.cashier, order.id)
      assert TableOrders.reject(ctx.cashier, order.id) == {:error, :not_available}

      assert TableOrders.release(ctx.cashier, order.id) == :ok
      assert status(order) == "new"

      assert TableOrders.reject(ctx.cashier, order.id) == :ok
      assert status(order) == "rejected"
      assert TableOrders.list_open(ctx.cashier) == []
    end

    test "a paid one waits for the barista", ctx do
      order = order!(ctx)
      {:ok, _} = TableOrders.take(ctx.cashier, order.id)
      assert {:ok, %{table_number: 2} = sale} = pay(ctx.cashier, order, ctx.menu)
      assert sale.barista_order.number == 1
    end

    test "paying copies the table and the name and marks the order paid", ctx do
      order = order!(ctx)
      {:ok, _} = TableOrders.take(ctx.cashier, order.id)

      assert {:ok, sale} = pay(ctx.cashier, order, ctx.menu)
      assert sale.table_number == 2
      assert sale.order_name == "Budi"

      paid = Zahlungs.Repo.get!(Zahlungs.TableOrders.Order, order.id)
      assert paid.status == "paid"
      assert paid.sale_id == sale.id
    end

    test "an order not taken by this cashier, or paid already, is refused", ctx do
      order = order!(ctx)
      count = fn -> length(Zahlungs.Sales.list_sales(store_scope(ctx.store))) end
      before = count.()

      assert pay(ctx.cashier, order, ctx.menu) == {:error, :table_order_unavailable}

      {:ok, _} = TableOrders.take(ctx.cashier, order.id)
      assert pay(colleague(ctx), order, ctx.menu) == {:error, :table_order_unavailable}
      assert {:ok, _} = pay(ctx.cashier, order, ctx.menu)
      assert pay(ctx.cashier, order, ctx.menu) == {:error, :table_order_unavailable}
      assert count.() == before + 1
    end
  end

  describe "closing the till" do
    test "closing one of two shifts frees its taken orders and keeps the new ones", ctx do
      kept = order!(ctx)
      taken = order!(ctx, "Sari")
      {:ok, _} = TableOrders.take(ctx.cashier, taken.id)
      _other = colleague(ctx)

      {:ok, _} = Zahlungs.Shifts.close_shift(Zahlungs.Shifts.current_shift(ctx.cashier), "0")

      assert status(kept) == "new"
      assert status(taken) == "new"
    end

    test "closing the last shift cancels what was not paid", ctx do
      order = order!(ctx)
      {:ok, _} = Zahlungs.Shifts.close_shift(Zahlungs.Shifts.current_shift(ctx.cashier), "0")

      closed = Zahlungs.Repo.get!(Zahlungs.TableOrders.Order, order.id)
      assert closed.status == "cancelled"
      assert closed.cancel_reason == "kasir tutup"
    end
  end

  describe "waiting/2" do
    # An order waiting in `store`, written directly (the table is only a
    # reference here).
    defp waiting_in(store, table) do
      Zahlungs.Repo.insert!(%Zahlungs.TableOrders.Order{
        store_id: store.id,
        dining_table_id: table.id,
        table_number: table.number,
        customer_name: "Sari"
      })
    end

    defp now, do: NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    test "counts the new orders of the scope's store and the oldest wait", ctx do
      now = now()
      {:ok, first} = TableOrders.place(ctx.one.token, "Budi", %{"#{ctx.menu.id}" => 1})
      {:ok, _} = TableOrders.place(ctx.two.token, "Sari", %{"#{ctx.menu.id}" => 1})

      Zahlungs.Repo.update_all(
        from(o in Zahlungs.TableOrders.Order, where: o.id == ^first.id),
        set: [inserted_at: NaiveDateTime.add(now, -900)]
      )

      assert %{count: 2, oldest_seconds: 900} =
               TableOrders.waiting(store_scope(ctx.store), now)
    end

    test "a taken order no longer waits", ctx do
      {:ok, order} = TableOrders.place(ctx.one.token, "Budi", %{"#{ctx.menu.id}" => 1})
      {:ok, _} = TableOrders.take(ctx.cashier, order.id)

      assert %{count: 0, oldest_seconds: nil} =
               TableOrders.waiting(store_scope(ctx.store), now())
    end

    test "all stores counts every store of the organization, not another's", ctx do
      waiting_in(ctx.store, ctx.one)
      waiting_in(coffee_store_fixture(), ctx.one)
      other = organization_fixture()
      in_org(other, fn -> waiting_in(coffee_store_fixture(), ctx.one) end)

      assert %{count: 2} = TableOrders.waiting(Zahlungs.Scope.for_user(ctx.admin, "all"), now())
    end

    test "the admin overview lists table orders first", ctx do
      {:ok, _} = TableOrders.place(ctx.one.token, "Budi", %{"#{ctx.menu.id}" => 1})

      overview =
        Zahlungs.Home.admin_overview(Zahlungs.Scope.for_user(ctx.admin, ctx.store.id), now())

      assert hd(overview.actions) == {:table_orders, 1}
      assert is_integer(overview.table_orders_oldest)
    end
  end
end
