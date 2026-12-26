defmodule ZahlungsWeb.PlatformLive.CentralCopyTest do
  # Not async: the products are the whole platform's.
  use ZahlungsWeb.ConnCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.CentralServicesFixtures
  import Zahlungs.ServicesFixtures
  import Zahlungs.StoresFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Accounts, CentralServices}
  alias ZahlungsWeb.PlatformLive.CentralCopy

  setup do
    clear_central_services()
    # First, or the product fixture below would make it the current one.
    default_org()
    org = organization_fixture(%{name: "Toko Contoh Salin"})

    [a, b, bill] =
      in_org(org, fn ->
        service_product_fixture(%{name: "Tanpa kode"})

        [
          service_product_fixture(%{name: "Pulsa A", provider_code: "A"}),
          service_product_fixture(%{name: "Pulsa B", provider_code: "B"}),
          service_product_fixture(%{
            name: "Tagihan C",
            category: "tagihan",
            provider_code: "C",
            cost: "2500"
          })
        ]
      end)

    %{operator: superadmin_fixture(), org: org, a: a, b: b, bill: bill}
  end

  defp open(operator, org),
    do: mount_live(CentralCopy, operator, action: :show, params: %{"id" => to_string(org.id)})

  defp form(products, changes \\ %{}) do
    %{
      "copy" =>
        Map.merge(
          %{
            "ids" => Enum.map(products, &to_string(&1.id)),
            "margin_type" => "amount",
            "margin_value" => "300",
            "price_rounding" => "0",
            "bill_fee" => "1.500"
          },
          changes
        )
    }
  end

  defp central(operator) do
    {:ok, products} = CentralServices.list_products(operator)
    products
  end

  defp ticked(socket),
    do: ~r/<input[^>]*name="copy\[ids\]\[\]"[^>]*checked/ |> Regex.scan(html(socket)) |> length()

  test "is for the platform operator only", %{conn: conn, operator: operator, org: org} do
    cashier = user_fixture()
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")

    for path <- ["/platform/services/copy", "/platform/services/copy/#{org.id}"] do
      assert conn |> get(path) |> redirected_to() == "/users/log_in"

      for user <- [cashier, admin],
          do: assert(build_conn() |> log_in_user(user) |> get(path) |> redirected_to() == "/")

      assert build_conn() |> log_in_user(operator) |> get(path) |> html_response(200) =~
               "Toko Contoh Salin"
    end
  end

  test "an organization is looked up by name", %{operator: operator} do
    socket = mount_live(CentralCopy, operator)
    assert socket |> event("search", %{"q" => "contoh salin"}) |> html() =~ "Toko Contoh Salin"
    assert socket |> event("search", %{"q" => "%zzz"}) |> html() =~ "Tidak ada usaha"

    assert html(socket) =~
             ~r/dengan kode yang sama\s+langsung mengikuti daftar pusat; untungnya tetap\./
  end

  test "all are ticked at first, and one left out stays out", ctx do
    socket = open(ctx.operator, ctx.org)
    assert ticked(socket) == 3
    assert html(socket) =~ "1 produk tanpa kode SBI"

    socket = event(socket, "change", form([ctx.a, ctx.bill]))
    assert ticked(socket) == 2

    socket = event(socket, "save", form([ctx.a, ctx.bill]))
    assert flash(socket, :info) == "2 produk disalin."
    assert [%{name: "Pulsa A"} = pulsa, %{name: "Tagihan C"} = bill] = central(ctx.operator)
    assert Decimal.equal?(pulsa.margin_value, 300)
    assert Decimal.equal?(bill.margin_value, 1500)
  end

  test "all can be ticked or cleared at once", ctx do
    socket = open(ctx.operator, ctx.org) |> event("tick", %{"all" => "false"})
    assert ticked(socket) == 0
    assert ticked(event(socket, "tick", %{"all" => "true"})) == 3
  end

  test "ticks and what was typed stay after a mistake", ctx do
    socket = open(ctx.operator, ctx.org)

    for {changes, message} <- [
          {%{"margin_value" => "1500000.00"}, "tulis seperti 1.500.000"},
          {%{"margin_value" => ""}, "wajib diisi"},
          {%{"bill_fee" => "1,500,000"}, "tulis seperti 1.500.000"},
          {%{"bill_fee" => ""}, "wajib diisi"},
          {%{"margin_type" => "percent", "margin_value" => "250"}, "paling banyak 100%"}
        ] do
      socket = event(socket, "save", form([ctx.a, ctx.bill], changes))
      assert html(socket) =~ message
      assert ticked(socket) == 2
      for {_key, value} <- changes, value != "", do: assert(html(socket) =~ ~s("#{value}"))
    end

    socket = event(socket, "save", form([]))
    assert flash(socket, :error) == "Pilih produk yang akan disalin."
    assert central(ctx.operator) == []
  end

  test "the margin is typed again for another kind", ctx do
    socket = open(ctx.operator, ctx.org)
    socket = event(socket, "change", form([ctx.a], %{"margin_value" => "1.500"}))
    changes = %{"margin_type" => "percent", "margin_value" => "1.500"}
    socket = event(socket, "change", form([ctx.a], changes))
    refute html(socket) =~ ~r/margin_value\]" value="1\.500"/
    assert html(socket) =~ ~r/id="copy-bill-fee"[^>]*value="1\.500"/
  end

  test "a list that changed meanwhile is shown again", ctx do
    socket = open(ctx.operator, ctx.org)
    # Off, so the organization's own doesn't follow it yet.
    central_product_fixture(ctx.operator, %{"provider_code" => "B", "active" => "false"})

    socket = event(socket, "save", form([ctx.a, ctx.b, ctx.bill]))
    assert flash(socket, :error) =~ "Daftarnya berubah"
    assert ticked(socket) == 2
    assert html(socket) =~ "1 produk sudah ada di daftar pusat"
    assert [_one] = central(ctx.operator)
  end

  test "an organization without anything to copy says so", %{operator: operator} do
    socket = open(operator, organization_fixture())
    assert html(socket) =~ "Tidak ada produk yang bisa disalin"
  end

  test "an unknown organization goes back to the list", %{operator: operator} do
    socket = mount_live(CentralCopy, operator, action: :show, params: %{"id" => "abc"})
    assert flash(socket, :error) == "Usaha tidak ditemukan."
  end
end
