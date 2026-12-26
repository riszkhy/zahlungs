defmodule Zahlungs.QueueScreenTest do
  @moduledoc "A coffee store's screen link and the queue numbers customers see."
  use Zahlungs.DataCase, async: true

  import Zahlungs.AccountsFixtures
  import Zahlungs.CatalogFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{Accounts, Barista, Organizations, QueueScreen, Repo, Sales, Stores}
  alias Zahlungs.Stores.Store

  defp admin(attrs \\ %{}) do
    {:ok, admin} = Accounts.set_user_role(user_fixture(attrs), "admin")
    admin
  end

  defp token(store), do: Repo.get!(Store, store.id).screen_token

  describe "new_link/2" do
    test "gives the store a link; a second one ends the first" do
      store = coffee_store_fixture()
      Barista.subscribe(store.id)

      assert {:ok, %Store{screen_token: first}} = QueueScreen.new_link(admin(), store.id)
      assert first =~ ~r/^[a-hjkmnp-z2-9]{10}$/
      assert_receive {:barista_changed, id} when id == store.id
      assert QueueScreen.get_store(first).id == store.id

      assert {:ok, %Store{screen_token: second}} = QueueScreen.new_link(admin(), "#{store.id}")
      assert second != first
      assert QueueScreen.get_store(first) == nil
      assert QueueScreen.get_store(second).id == store.id
    end

    test "is only for an admin of the store's organization, by the role in the database" do
      store = coffee_store_fixture()
      demoted = admin()
      {:ok, _} = Accounts.set_user_role(demoted, "cashier")
      elsewhere = in_org(organization_fixture(), fn -> coffee_store_fixture() end)

      assert QueueScreen.new_link(user_fixture(), store.id) == {:error, :not_admin}
      assert QueueScreen.new_link(demoted, store.id) == {:error, :not_admin}

      for id <- [elsewhere.id, "abc", nil, 0, "99999999999999999999"],
          do: assert(QueueScreen.new_link(admin(), id) == {:error, :not_found})

      retail = store_fixture()
      assert QueueScreen.new_link(admin(), retail.id) == {:error, :not_coffee}

      for %{id: id} <- [store, elsewhere, retail],
          do: assert(Repo.get!(Store, id, skip_org_id: true).screen_token == nil)
    end

    test "is the only way to set one" do
      store = coffee_store_fixture()
      {:ok, _} = Stores.update_store(store, %{"screen_token" => "x", "name" => "Kedai Baru"})
      assert token(store) == nil
    end
  end

  describe "get_store/1" do
    setup do
      {:ok, store} = QueueScreen.new_link(admin(), coffee_store_fixture().id)
      %{store: store, token: store.screen_token}
    end

    test "reads the link as someone types it", ctx do
      assert QueueScreen.get_store(" #{String.upcase(ctx.token)} ").id == ctx.store.id
    end

    test "crosses organizations and leaves the current one as it was", ctx do
      other = organization_fixture()

      in_org(other, fn ->
        assert QueueScreen.get_store(ctx.token).id == ctx.store.id
        assert Repo.get_org_id() == other.id
      end)
    end

    test "finds nothing for anything else", ctx do
      for bad <- [nil, "", %{}, ["x"], 1, "abc", String.duplicate("a", 10_000), <<255, 254>>],
          do: assert(QueueScreen.get_store(bad) == nil)

      {:ok, store} = Stores.set_store_active(ctx.store, false)
      assert QueueScreen.get_store(ctx.token) == nil
      {:ok, store} = Stores.set_store_active(store, true)
      assert QueueScreen.get_store(ctx.token).id == store.id

      {:ok, _} = Stores.update_store(store, %{business_type: "retail"})
      assert QueueScreen.get_store(ctx.token) == nil
    end

    test "a store that follows its organization is a coffee store as long as that is" do
      org = organization_fixture(%{business_type: "coffee"})

      in_org(org, fn ->
        {:ok, store} = QueueScreen.new_link(admin(), store_fixture().id)
        assert QueueScreen.get_store(store.screen_token).id == store.id

        {:ok, _} = Organizations.set_business_type(admin(), "retail")
        assert QueueScreen.get_store(store.screen_token) == nil
      end)
    end
  end

  describe "board/2" do
    setup do
      store = coffee_store_fixture()
      cashier = user_on_shift_fixture(%{store_id: store.id})
      %{store: store, cashier: cashier, scope: scope(cashier), kopi: menu_fixture()}
    end

    defp sell(ctx) do
      cart = [%{product_id: ctx.kopi.id, quantity: 1}]
      {:ok, sale} = Sales.create_sale(ctx.cashier, cart, %{amount_paid: "100000"})
      sale
    end

    defp set(sale, changes) do
      orders = from o in "barista_orders", where: o.sale_id == ^sale.id
      Repo.update_all(orders, set: changes)
    end

    defp ago(seconds), do: NaiveDateTime.add(now(), -seconds)
    defp now, do: ~N[2026-12-26 10:00:00]

    defp numbers(ctx, now \\ NaiveDateTime.utc_now()) do
      board = QueueScreen.board(ctx.store, now)
      {Enum.map(board.making, & &1.number), Enum.map(board.ready, & &1.number)}
    end

    test "follows Selesai and Kembalikan", ctx do
      [first, second] = [sell(ctx), sell(ctx)]
      assert numbers(ctx) == {[1, 2], []}

      Barista.finish(ctx.scope, first.barista_order.id)
      assert numbers(ctx) == {[2], [1]}
      Barista.undo(ctx.scope, first.barista_order.id)
      assert numbers(ctx) == {[1, 2], []}

      Barista.finish(ctx.scope, first.barista_order.id)
      set(first, done_at: NaiveDateTime.add(NaiveDateTime.utc_now(:second), -5))
      Barista.finish(ctx.scope, second.barista_order.id)
      assert numbers(ctx) == {[], [2, 1]}
    end

    test "a sale taken back leaves at once, made or not", ctx do
      [waiting, made, returned, put_away] = for _ <- 1..4, do: sell(ctx)
      for sale <- [made, returned], do: Barista.finish(ctx.scope, sale.barista_order.id)

      for sale <- [waiting, made, put_away],
          do: {:ok, _} = Sales.void_sale(sale, ctx.cashier, "salah input")

      {:ok, _} = Sales.return_sale(returned, admin(%{store_id: ctx.store.id}))
      Barista.finish(ctx.scope, put_away.barista_order.id)
      assert numbers(ctx) == {[], []}
    end

    test "a number stays ready for ten minutes, and in the making for twelve hours", ctx do
      [just, gone, old, young, forgotten] = for _ <- 1..5, do: sell(ctx)
      done = &set(&1, status: "done", inserted_at: ago(900), done_at: ago(&2))
      done.(just, 599)
      done.(gone, 600)
      set(old, inserted_at: ago(12 * 3600 + 60))
      set(young, inserted_at: ago(12 * 3600 - 60))
      set(forgotten, status: "done", inserted_at: ago(12 * 3600 + 60), done_at: ago(5))

      assert numbers(ctx, now()) == {[4], [1]}
    end

    test "says the number and the table, and nothing else of the order", ctx do
      sale = sell(ctx)
      sales = from s in "sales", where: s.id == ^sale.id
      Repo.update_all(sales, set: [table_number: 3, order_name: "Sari"])
      sell(ctx)
      day = Date.to_iso8601(sale.barista_order.day)

      assert QueueScreen.board(ctx.store).making == [
               %{number: 1, table: 3, key: "#{day}-1"},
               %{number: 2, table: nil, key: "#{day}-2"}
             ]
    end

    test "another store's numbers are never there", ctx do
      elsewhere = coffee_store_fixture()
      sell(%{ctx | cashier: user_on_shift_fixture(%{store_id: elsewhere.id})})
      assert numbers(ctx) == {[], []}
    end
  end
end
