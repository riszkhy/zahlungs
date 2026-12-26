defmodule ZahlungsWeb.ServiceProductExportControllerTest do
  use ZahlungsWeb.ConnCase, async: false

  import Ecto.Query, only: [where: 2]
  import Zahlungs.AccountsFixtures
  import Zahlungs.CentralServicesFixtures
  import Zahlungs.ServicesFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.Repo
  alias Zahlungs.Services.{CentralCatalog, Product}

  defp admin do
    {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
    admin
  end

  defp sheet(conn) do
    {:ok, files} = :zip.unzip(response(conn, 200), [:memory])

    files
    |> Map.new(fn {name, content} -> {to_string(name), content} end)
    |> Map.fetch!("xl/worksheets/sheet1.xml")
  end

  test "cashiers can't export", %{conn: conn} do
    conn = conn |> log_in_user(user_fixture()) |> get("/admin/services/export.xlsx")
    assert redirected_to(conn) == "/"
  end

  test "an admin downloads the list as an Excel file", %{conn: conn} do
    product =
      service_product_fixture(%{name: "Pulsa Ekspor #{System.unique_integer([:positive])}"})

    conn = conn |> log_in_user(admin()) |> get("/admin/services/export.xlsx")

    assert [content_type] = get_resp_header(conn, "content-type")
    assert content_type =~ "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"

    assert [disposition] = get_resp_header(conn, "content-disposition")
    assert disposition =~ ~r/attachment; filename="produk-layanan-semua-\d{4}-\d{2}-\d{2}\.xlsx"/

    xml = sheet(conn)
    assert xml =~ "Harga jual"
    assert xml =~ product.name
    # Cost 10.150 + margin 1.850 = 12.000, written as numbers.
    assert xml =~ "<v>10150.00</v>"
    assert xml =~ "<v>12000.00</v>"
  end

  test "the file follows the page's filters", %{conn: conn} do
    n = System.unique_integer([:positive])
    pulsa = service_product_fixture(%{name: "Pulsa #{n}"})
    token = service_product_fixture(%{name: "Token #{n}", category: "token_pln"})

    conn =
      conn
      |> log_in_user(admin())
      |> get("/admin/services/export.xlsx?category=pulsa")

    assert [disposition] = get_resp_header(conn, "content-disposition")
    assert disposition =~ "produk-layanan-pulsa-"

    xml = sheet(conn)
    assert xml =~ pulsa.name
    refute xml =~ token.name
  end

  test "on an own account it holds the operator's cost, the margin set on it and typed products",
       %{conn: conn} do
    admin = admin()
    clear_central_services()
    operator = superadmin_fixture()
    pulsa = central_product_fixture(operator, %{"name" => "Pulsa Pusat"})
    bill = central_bill_fixture(operator)
    fee = %{"margin_type" => "amount", "margin_value" => "1600", "bill_fee" => "3000"}
    margins = Map.put(fee, "price_rounding", "0")
    {:ok, 2} = CentralCatalog.set_margins(admin, [pulsa.id, bill.id], margins)
    service_product_fixture(%{name: "Pulsa Lama"})
    deposit_account_fixture()

    # As on a bill typed with 2% before it was linked.
    Repo.update_all(where(Product, central_product_id: ^bill.id),
      set: [margin_type: "percent", margin_value: Decimal.new(2)]
    )

    xml = conn |> log_in_user(admin) |> get("/admin/services/export.xlsx") |> sheet()

    for shown <- ["Modal", "Pulsa Pusat", "Pulsa Lama", "<v>10150.00</v>"],
        do: assert(xml =~ shown)

    assert xml =~ "<v>11750.00</v>"
    assert xml =~ "<v>3000.00</v>"
    refute xml =~ "Persen"
    refute xml =~ "Harga usaha"
    refute xml =~ "10400"
  end

  test "another organization's products are not in it", %{conn: conn} do
    admin = admin()

    theirs =
      in_org(organization_fixture(), fn ->
        service_product_fixture(%{name: "Asing #{System.unique_integer([:positive])}"})
      end)

    xml = conn |> log_in_user(admin) |> get("/admin/services/export.xlsx") |> sheet()
    refute xml =~ theirs.name
  end
end
