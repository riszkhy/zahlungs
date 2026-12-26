defmodule Zahlungs.SalesConcurrencyTest do
  @moduledoc """
  One cart sent several times at once: every process has its own database
  connection and commits, which the sandbox can't show. The rows are this
  file's own and deleted afterwards.
  """
  use ExUnit.Case, async: false

  import Ecto.Query
  import Zahlungs.CatalogFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures

  alias Ecto.Adapters.SQL.Sandbox
  alias Zahlungs.{Repo, Sales}

  setup do
    ctx =
      committed(fn ->
        org = default_org()
        user = user_on_shift_fixture()
        product = product_fixture(price: Decimal.new("1000"), stock: 10)
        %{org: org, user: user, product: product}
      end)

    on_exit(fn -> committed(fn -> clean_up(ctx) end) end)
    ctx
  end

  defp committed(fun), do: Sandbox.unboxed_run(Repo, fun)

  defp clean_up(%{org: org, user: user, product: product}) do
    stores = Repo.all(from s in "stores", where: s.organization_id == ^org.id, select: s.id)
    sales = Repo.all(from s in "sales", where: s.store_id in ^stores, select: s.id)

    Repo.delete_all(from i in "sale_items", where: i.sale_id in ^sales)
    Repo.delete_all(from s in "sales", where: s.id in ^sales)
    Repo.delete_all(from s in "cashier_shifts", where: s.store_id in ^stores)
    Repo.delete_all(from p in "product_stocks", where: p.product_id == ^product.id)
    Repo.delete_all(from p in "products", where: p.id == ^product.id)
    Repo.delete_all(from t in "users_tokens", where: t.user_id == ^user.id)
    Repo.delete_all(from u in "users", where: u.id == ^user.id)
    Repo.delete_all(from s in "stores", where: s.id in ^stores)
    Repo.delete_all(from o in "organizations", where: o.id == ^org.id)
  end

  test "a cart sent four times at once is one sale", ctx do
    cart = [%{product_id: ctx.product.id, quantity: 2}]
    payment = %{amount_paid: "2000", client_ref: Ecto.UUID.generate()}

    results =
      1..4
      |> Enum.map(fn _ ->
        Task.async(fn -> committed(fn -> Sales.create_sale(ctx.user, cart, payment) end) end)
      end)
      |> Task.await_many(60_000)

    assert [{:ok, sale}] = Enum.filter(results, &match?({:ok, _}, &1))
    again = for {:error, {:already_recorded, sale}} <- results, do: sale.id
    assert again == List.duplicate(sale.id, 3)

    stock =
      committed(fn ->
        Repo.one(
          from s in "product_stocks", where: s.product_id == ^ctx.product.id, select: s.stock
        )
      end)

    assert stock == 8
  end
end
