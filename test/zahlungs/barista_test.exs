defmodule Zahlungs.BaristaTest do
  @moduledoc "The orders a coffee store's barista has to make."
  use Zahlungs.DataCase, async: true

  import Zahlungs.AccountsFixtures
  import Zahlungs.CatalogFixtures
  import Zahlungs.CustomersFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{Accounts, Barista, Catalog, LocalTime, Repo, Sales, Shifts}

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

    test "a cart sent twice takes one number, and shows it again", ctx do
      payment = %{client_ref: Ecto.UUID.generate()}
      sale = sell(ctx.cashier, [ctx.kopi], payment)

      assert {:error, {:already_recorded, again}} = create(ctx.cashier, [ctx.kopi], payment)
      assert again.id == sale.id
      assert again.barista_order.number == sale.barista_order.number
      assert sell(ctx.cashier, [ctx.kopi]).barista_order.number == 2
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

  defp numbers(orders), do: Enum.map(orders, & &1.number)

  # The numbers waiting, then those finished last.
  defp queue(user, now \\ NaiveDateTime.utc_now()) do
    %{waiting: waiting, done: done} = Barista.list(scope(user), now)
    {numbers(waiting), numbers(done)}
  end

  defp order(user, products), do: sell(user, products).barista_order

  describe "list/2" do
    test "has the menu items only, with what was chosen", ctx do
      size = option_group_fixture(name: "Ukuran", products: [ctx.kopi])
      teh = menu_fixture(%{name: "Teh Tarik"})
      water = goods(ctx.store)

      cart = [
        %{product_id: water.id, quantity: 1},
        %{
          product_id: ctx.kopi.id,
          quantity: 2,
          option_ids: [option_id(size, "Besar")],
          note: "es sedikit"
        },
        %{product_id: teh.id, quantity: 1}
      ]

      {:ok, sale} = Sales.create_sale(ctx.cashier, cart, %{amount_paid: "100000"})
      assert %{waiting: [order], done: []} = Barista.list(scope(ctx.cashier))
      assert order.sale.id == sale.id
      assert [kopi, teh] = order.sale.items
      assert {kopi.product.name, kopi.quantity, kopi.note} == {"Es Kopi Susu", 2, "es sedikit"}
      assert Enum.map(kopi.options, & &1.name) == ["Besar"]
      assert {teh.product.name, teh.quantity, teh.note, teh.options} == {"Teh Tarik", 1, nil, []}
      refute Barista.cancelled?(order)
    end

    test "is the store's own, the oldest first", ctx do
      for _ <- 1..3, do: order(ctx.cashier, [ctx.kopi])
      elsewhere = user_on_shift_fixture(%{store_id: coffee_store_fixture().id})

      assert queue(ctx.cashier) == {[1, 2, 3], []}
      assert queue(elsewhere) == {[], []}
    end

    test "still names a menu item deleted since", ctx do
      order(ctx.cashier, [ctx.kopi])
      {:ok, _} = Catalog.delete_product(ctx.kopi)
      %{waiting: [order]} = Barista.list(scope(ctx.cashier))
      assert hd(order.sale.items).product.name == "Es Kopi Susu"
    end

    test "forgets an order 12 hours after it was paid", ctx do
      waiting = order(ctx.cashier, [ctx.kopi])
      done = order(ctx.cashier, [ctx.kopi])
      :ok = Barista.finish(scope(ctx.cashier), done.id)
      later = &NaiveDateTime.add(waiting.inserted_at, &1 * 60)

      assert queue(ctx.cashier, later.(11 * 60 + 59)) == {[1], [2]}
      assert queue(ctx.cashier, later.(12 * 60 + 1)) == {[], []}
    end

    test "closing the shift keeps what is still to be made", ctx do
      order(ctx.cashier, [ctx.kopi])
      done = order(ctx.cashier, [ctx.kopi])
      :ok = Barista.finish(scope(ctx.cashier), done.id)
      shift = Shifts.current_shift(ctx.cashier)
      {:ok, _} = Shifts.close_shift(shift, "0")
      assert queue(ctx.cashier) == {[1], [2]}
    end
  end

  describe "finish/2 and undo/2" do
    test "move an order between the lists, keeping who finished it", ctx do
      [_, second, _] = for _ <- 1..3, do: order(ctx.cashier, [ctx.kopi])
      barista = user_fixture(%{store_id: ctx.store.id})

      assert Barista.finish(scope(barista), "#{second.id}") == :ok
      assert queue(ctx.cashier) == {[1, 3], [2]}
      assert %{status: "done", done_at: %NaiveDateTime{}} = saved = Repo.reload!(second)
      assert saved.done_by_id == barista.id

      assert Barista.undo(scope(barista), second.id) == :ok
      assert queue(ctx.cashier) == {[1, 2, 3], []}
      assert %{status: "waiting", done_at: nil, done_by_id: nil} = Repo.reload!(second)
    end

    test "a second press changes nothing and tells no one", ctx do
      order = order(ctx.cashier, [ctx.kopi])
      other = user_fixture(%{store_id: ctx.store.id})
      Barista.subscribe(ctx.store.id)

      assert Barista.undo(scope(ctx.cashier), order.id) == :ok
      refute_received {:barista_changed, _}

      assert Barista.finish(scope(ctx.cashier), order.id) == :ok
      assert_received {:barista_changed, _}
      saved = Repo.reload!(order)

      assert Barista.finish(scope(other), order.id) == :ok
      refute_received {:barista_changed, _}
      assert Repo.reload!(order) == saved
    end

    test "an id that isn't this store's does nothing", ctx do
      mine = order(ctx.cashier, [ctx.kopi])
      elsewhere = scope(user_on_shift_fixture(%{store_id: coffee_store_fixture().id}))

      abroad =
        in_org(organization_fixture(), fn ->
          scope(user_fixture(%{store_id: coffee_store_fixture().id}))
        end)

      for scope <- [elsewhere, abroad], do: assert(Barista.finish(scope, mine.id) == :ok)

      for id <- ["abc", "", nil, "-1", "99999999999999999999", 99_999_999_999_999_999_999] do
        assert Barista.finish(scope(ctx.cashier), id) == :ok
        assert Barista.undo(scope(ctx.cashier), id) == :ok
      end

      assert queue(ctx.cashier) == {[1], []}

      :ok = Barista.finish(scope(ctx.cashier), mine.id)
      for scope <- [elsewhere, abroad], do: assert(Barista.undo(scope, mine.id) == :ok)
      assert queue(ctx.cashier) == {[], [1]}
    end

    test "the ten finished last, the latest first", ctx do
      orders = for _ <- 1..11, do: order(ctx.cashier, [ctx.kopi])

      for {order, second} <- Enum.with_index(orders) do
        :ok = Barista.finish(scope(ctx.cashier), order.id)
        done_at = NaiveDateTime.add(order.inserted_at, second)

        Repo.update_all(from(o in Barista.Order, where: o.id == ^order.id),
          set: [done_at: done_at]
        )
      end

      assert queue(ctx.cashier) == {[], Enum.to_list(11..2//-1)}
    end
  end

  describe "a sale taken back" do
    setup ctx do
      {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
      void = fn sale -> {:ok, _} = Sales.void_sale(sale, ctx.cashier, "salah input") end
      %{undone_by: [void, fn sale -> {:ok, _} = Sales.return_sale(sale, admin) end]}
    end

    test "stays on the screen, cancelled, until it is put away", ctx do
      for take_back <- ctx.undone_by do
        sale = sell(ctx.cashier, [ctx.kopi])
        take_back.(sale)
        assert %{waiting: [order]} = Barista.list(scope(ctx.cashier))
        assert Barista.cancelled?(order)

        :ok = Barista.finish(scope(ctx.cashier), order.id)
        assert queue(ctx.cashier) == {[], []}

        :ok = Barista.undo(scope(ctx.cashier), order.id)
        assert queue(ctx.cashier) == {[], []}
      end
    end

    test "after it was finished, isn't listed any more", ctx do
      for take_back <- ctx.undone_by do
        sale = sell(ctx.cashier, [ctx.kopi])
        :ok = Barista.finish(scope(ctx.cashier), sale.barista_order.id)
        take_back.(sale)
        assert queue(ctx.cashier) == {[], []}
      end
    end
  end
end
