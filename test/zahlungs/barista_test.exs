defmodule Zahlungs.BaristaTest do
  @moduledoc "The orders a coffee store's barista has to make."
  use Zahlungs.DataCase, async: true

  import Zahlungs.AccountsFixtures
  import Zahlungs.CatalogFixtures
  import Zahlungs.CustomersFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{Accounts, Barista, Catalog, LocalTime, Repo, Sales}

  setup do
    store = coffee_store_fixture()
    cashier = user_on_shift_fixture(%{store_id: store.id})
    %{store: store, cashier: cashier, kopi: menu_fixture(%{name: "Es Kopi Susu"})}
  end

  defp goods(store, attrs \\ %{}) do
    attrs =
      Enum.into(attrs, %{sku: unique_sku(), name: "Air Mineral", price: "4000", stock: 5})

    {:ok, product} = Catalog.create_product(store_scope(store), attrs)
    product
  end

  defp create(user, products, payment \\ %{}) do
    cart = for product <- products, do: %{product_id: product.id, quantity: 1}
    Sales.create_sale(user, cart, Map.merge(%{amount_paid: "100000"}, payment))
  end

  defp sell(user, products, payment \\ %{}) do
    {:ok, sale} = create(user, products, payment)
    sale
  end

  describe "the queue number" do
    test "counts a store's orders with menu items", ctx do
      assert %{number: 1, status: "waiting"} = sell(ctx.cashier, [ctx.kopi]).barista_order
      assert %{number: 2} = order = sell(ctx.cashier, [ctx.kopi]).barista_order
      assert order.store_id == ctx.store.id
      assert order.day == LocalTime.today(ctx.store)

      elsewhere = user_on_shift_fixture(%{store_id: coffee_store_fixture().id})
      assert sell(elsewhere, [ctx.kopi]).barista_order.number == 1
      assert sell(ctx.cashier, [ctx.kopi]).barista_order.number == 3
    end

    test "is read again with the sale", ctx do
      sale = sell(ctx.cashier, [ctx.kopi])
      assert Sales.get_sale!(store_scope(ctx.store), sale.id).barista_order.number == 1
    end

    test "goods alone don't join the queue, in a coffee store or a retail one", ctx do
      water = goods(ctx.store)
      assert sell(ctx.cashier, [water]).barista_order == nil
      assert sell(user_on_shift_fixture(), [product_fixture()]).barista_order == nil
      assert sell(ctx.cashier, [water, ctx.kopi]).barista_order.number == 1
    end

    test "a refused sale takes none", ctx do
      water = goods(ctx.store, stock: 0)
      Barista.subscribe(ctx.store.id)

      assert {:error, {:insufficient_stock, _}} = create(ctx.cashier, [ctx.kopi, water])
      assert Repo.all(from o in Barista.Order, where: o.store_id == ^ctx.store.id) == []
      refute_received {:barista_changed, _}
      assert sell(ctx.cashier, [ctx.kopi]).barista_order.number == 1
    end

    test "a sale on credit joins too", ctx do
      sale =
        sell(ctx.cashier, [ctx.kopi], %{
          payment_method: "credit",
          customer_id: customer_fixture().id,
          amount_paid: "",
          due_date: Date.add(LocalTime.today(ctx.store), 7)
        })

      assert sale.barista_order.number == 1
    end

    test "starts again at 1 on another day", ctx do
      water = goods(ctx.store)
      # Goods alone: these sales have no order of their own yet.
      [a, b, c, d] = for _ <- 1..4, do: sell(ctx.cashier, [water])

      assert {:ok, %{number: 1}} = Barista.enqueue(a, ctx.store, ~D[2026-12-26])
      assert {:ok, %{number: 2}} = Barista.enqueue(b, ctx.store, ~D[2026-12-26])

      assert {:ok, %{number: 1, day: ~D[2026-12-27]}} =
               Barista.enqueue(c, ctx.store, ~D[2026-12-27])

      assert {:ok, %{number: 2}} = Barista.enqueue(d, ctx.store, ~D[2026-12-27])
    end

    test "the day is the store's own", ctx do
      days =
        for offset <- [14, -11] do
          store = coffee_store_fixture(%{utc_offset_hours: offset})
          order = sell(user_on_shift_fixture(%{store_id: store.id}), [ctx.kopi]).barista_order
          assert order.day == LocalTime.today(store)
          order.day
        end

      # 25 hours apart: never the same day.
      assert length(Enum.uniq(days)) == 2
    end
  end

  test "the store's screens hear of a sale, a void and a return", ctx do
    Barista.subscribe(ctx.store.id)
    store_id = ctx.store.id
    first = sell(ctx.cashier, [ctx.kopi])
    assert_received {:barista_changed, ^store_id}
    second = sell(ctx.cashier, [ctx.kopi])
    assert_received {:barista_changed, ^store_id}

    {:ok, _} = Sales.void_sale(first, ctx.cashier, "salah input")
    assert_received {:barista_changed, ^store_id}
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    {:ok, _} = Sales.return_sale(second, admin)
    assert_received {:barista_changed, ^store_id}
  end
end
