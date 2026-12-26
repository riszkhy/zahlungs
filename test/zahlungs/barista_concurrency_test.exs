defmodule Zahlungs.BaristaConcurrencyTest do
  @moduledoc """
  Cashiers of one coffee store paying at the same moment: every process has its
  own database connection and commits, which the sandbox can't show. The rows
  are this file's own and deleted afterwards.
  """
  use ExUnit.Case, async: false

  import Ecto.Query
  import Zahlungs.CatalogFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures

  alias Ecto.Adapters.SQL.Sandbox
  alias Zahlungs.{Barista, Catalog, Repo, Sales}

  setup do
    ctx = committed(&prepare/0)
    on_exit(fn -> committed(fn -> clean_up(ctx) end) end)
    ctx
  end

  defp committed(fun), do: Sandbox.unboxed_run(Repo, fun)

  defp prepare do
    org = default_org()
    store = coffee_store_fixture()
    cashiers = for _ <- 1..4, do: user_on_shift_fixture(%{store_id: store.id})
    kopi = menu_fixture(%{name: "Es Kopi Susu"})
    attrs = %{sku: unique_sku(), name: "Air Mineral", price: "4000", stock: 50}
    {:ok, water} = Catalog.create_product(store_scope(store), attrs)
    %{org: org, store: store, cashiers: cashiers, kopi: kopi, water: water}
  end

  defp clean_up(%{org: org}) do
    stores = Repo.all(from s in "stores", where: s.organization_id == ^org.id, select: s.id)
    users = Repo.all(from u in "users", where: u.organization_id == ^org.id, select: u.id)
    products = Repo.all(from p in "products", where: p.organization_id == ^org.id, select: p.id)
    sales = Repo.all(from s in "sales", where: s.store_id in ^stores, select: s.id)

    Repo.delete_all(from o in "barista_orders", where: o.store_id in ^stores)
    Repo.delete_all(from c in "barista_counters", where: c.store_id in ^stores)
    Repo.delete_all(from i in "sale_items", where: i.sale_id in ^sales)
    Repo.delete_all(from s in "sales", where: s.id in ^sales)
    Repo.delete_all(from s in "cashier_shifts", where: s.store_id in ^stores)
    Repo.delete_all(from p in "product_stocks", where: p.store_id in ^stores)
    Repo.delete_all(from p in "products", where: p.id in ^products)
    Repo.delete_all(from c in "categories", where: c.organization_id == ^org.id)
    Repo.delete_all(from t in "users_tokens", where: t.user_id in ^users)
    Repo.delete_all(from u in "users", where: u.id in ^users)
    Repo.delete_all(from s in "stores", where: s.id in ^stores)
    Repo.delete_all(from o in "organizations", where: o.id == ^org.id)
  end

  test "all are recorded once, each with its own number", ctx do
    cart = for product <- [ctx.kopi, ctx.water], do: %{product_id: product.id, quantity: 1}

    results =
      ctx.cashiers
      |> Enum.map(fn cashier ->
        Task.async(fn ->
          committed(fn ->
            for _ <- 1..3, do: Sales.create_sale(cashier, cart, %{amount_paid: "100000"})
          end)
        end)
      end)
      |> Task.await_many(60_000)
      |> List.flatten()

    assert Enum.all?(results, &match?({:ok, _}, &1))
    numbers = for {:ok, sale} <- results, do: sale.barista_order.number
    assert Enum.sort(numbers) == Enum.to_list(1..12)

    committed(fn ->
      in_store = from s in "sales", where: s.store_id == ^ctx.store.id
      assert Repo.aggregate(in_store, :count) == 12

      left = from p in "product_stocks", where: p.product_id == ^ctx.water.id, select: p.stock
      assert Repo.all(left) == [38]
    end)
  end

  test "baristas pressing at once, also while a sale is voided, see no error", ctx do
    [cashier | _] = ctx.cashiers
    cart = [%{product_id: ctx.kopi.id, quantity: 1}]

    sales =
      committed(fn ->
        for _ <- 1..4 do
          {:ok, sale} = Sales.create_sale(cashier, cart, %{amount_paid: "100000"})
          sale
        end
      end)

    ids = Enum.map(sales, & &1.barista_order.id)

    press = fn user ->
      for id <- ids do
        assert Barista.finish(scope(user), id) == :ok
        assert Barista.undo(scope(user), id) == :ok
        assert Barista.finish(scope(user), id) == :ok
      end
    end

    void = fn -> for sale <- sales, do: {:ok, _} = Sales.void_sale(sale, cashier, "salah") end

    [void | for(user <- ctx.cashiers, do: fn -> press.(user) end)]
    |> Enum.map(fn fun -> Task.async(fn -> committed(fun) end) end)
    |> Task.await_many(60_000)

    committed(fn ->
      orders = from o in "barista_orders", where: o.id in ^ids, select: o.status
      assert Repo.all(orders) == List.duplicate("done", 4)
      assert %{waiting: [], done: []} = Barista.list(scope(cashier))
    end)
  end
end
