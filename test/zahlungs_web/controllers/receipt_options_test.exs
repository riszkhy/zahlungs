defmodule ZahlungsWeb.ReceiptOptionsTest do
  @moduledoc "What was chosen with a menu item, on the printed receipt and the sale detail."
  use ZahlungsWeb.ConnCase, async: true

  import Phoenix.LiveViewTest, only: [render_component: 2]
  import Zahlungs.CatalogFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.Sales

  setup do
    user = user_on_shift_fixture(%{store_id: coffee_store_fixture().id})
    kopi = menu_fixture(%{name: "Es Kopi Susu", price: Decimal.new(18_000)})
    size = option_group_fixture(name: "Ukuran", products: [kopi])

    extra =
      option_group_fixture(
        name: "Tambahan",
        kind: "many",
        options: [{"Extra shot", 6000, 2500}],
        products: [kopi]
      )

    ids = [option_id(size, "Besar"), option_id(extra, "Extra shot")]
    %{user: user, kopi: kopi, ids: ids}
  end

  defp sell(user, line) do
    {:ok, sale} = Sales.create_sale(user, [Map.put(line, :quantity, 1)], %{amount_paid: "100000"})
    sale
  end

  # The printed receipt, then the sale detail.
  defp shown(ctx, sale) do
    printed =
      ctx.conn |> log_in_user(ctx.user) |> get("/sales/#{sale.id}/receipt") |> html_response(200)

    detail = render_component(&ZahlungsWeb.CoreComponents.sale_receipt/1, sale: sale)
    [printed, detail]
  end

  test "the options and the note are under the name, without a price each", ctx do
    sale =
      sell(ctx.user, %{product_id: ctx.kopi.id, option_ids: ctx.ids, note: "es <sedikit>"})

    for html <- shown(ctx, sale) do
      assert html =~ "Besar, Extra shot"
      assert html =~ "Catatan: es &lt;sedikit&gt;"
      assert html =~ "29.000"
      refute html =~ "6.000"
    end
  end

  test "a line with neither has nothing extra", ctx do
    teh = menu_fixture(%{name: "Teh Tarik"})
    sale = sell(ctx.user, %{product_id: teh.id})

    for html <- shown(ctx, sale) do
      assert html =~ "Teh Tarik"
      refute html =~ "Catatan"
      refute html =~ "<small"
    end
  end
end
