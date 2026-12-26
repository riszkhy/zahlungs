defmodule ZahlungsWeb.ReceiptBaristaTest do
  @moduledoc "The queue number on the printed receipt, the sale detail and after paying."
  use ZahlungsWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]
  import Zahlungs.CatalogFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Catalog, Repo, Sales}
  alias ZahlungsWeb.{CashierLive, SalesLive}

  setup do
    store = coffee_store_fixture()
    %{store: store, user: user_on_shift_fixture(%{store_id: store.id})}
  end

  defp sell(user, product) do
    cart = [%{product_id: product.id, quantity: 1}]
    {:ok, sale} = Sales.create_sale(user, cart, %{amount_paid: "100000"})
    sale
  end

  # The printed receipt, then the sale detail.
  defp shown(ctx, user, sale) do
    printed =
      ctx.conn |> log_in_user(user) |> get("/sales/#{sale.id}/receipt") |> html_response(200)

    detail =
      mount_live(SalesLive.Index, user, action: :show, params: %{"id" => "#{sale.id}"})

    [printed, html(detail)]
  end

  test "a sale with a menu item shows its number", ctx do
    kopi = menu_fixture(%{name: "Es Kopi Susu"})
    sell(ctx.user, kopi)
    sale = sell(ctx.user, kopi)
    for html <- shown(ctx, ctx.user, sale), do: assert(html =~ "Antrean 2")
  end

  test "goods alone, a retail store's sale and one from before have none", ctx do
    attrs = %{sku: unique_sku(), name: "Air Mineral", price: "4000", stock: 5}
    {:ok, water} = Catalog.create_product(store_scope(ctx.store), attrs)
    retail = user_on_shift_fixture()
    old = sell(ctx.user, menu_fixture())
    Repo.delete_all(from o in "barista_orders", where: o.sale_id == ^old.id)

    for {user, sale} <- [
          {ctx.user, sell(ctx.user, water)},
          {retail, sell(retail, product_fixture())},
          {ctx.user, old}
        ],
        html <- shown(ctx, user, sale) do
      refute html =~ "Antrean"
    end
  end

  test "the cashier sees it right after paying", ctx do
    kopi = menu_fixture(%{name: "Es Kopi Susu"})

    socket =
      CashierLive
      |> mount_live(ctx.user)
      |> event("add", %{"id" => kopi.id})
      |> event("set_amount_paid", %{"value" => "100000"})
      |> event("review_checkout")
      |> event("confirm_checkout")

    assert html(socket) =~ "Antrean 1"
  end
end
