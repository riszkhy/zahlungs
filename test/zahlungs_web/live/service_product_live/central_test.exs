defmodule ZahlungsWeb.ServiceProductLive.CentralTest do
  # Not async: the operator's products and account are the whole platform's.
  use ZahlungsWeb.ConnCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.CentralServicesFixtures
  import Zahlungs.StoresFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Accounts, CentralServices, Services}
  alias ZahlungsWeb.PlatformLive
  alias ZahlungsWeb.ServiceProductLive.{Central, Index}

  setup do
    clear_central_services()
    org = default_org()
    operator = superadmin_fixture()
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    central_account_fixture(operator)
    {:ok, _} = CentralServices.set_source(operator, org.id, "central")
    pulsa = central_product_fixture(operator, %{"name" => "Pulsa Contoh"})
    bill = central_bill_fixture(operator)
    %{operator: operator, admin: admin, org: org, pulsa: pulsa, bill: bill}
  end

  defp text(socket) do
    socket |> html() |> String.replace(~r/<[^>]*>/, " ") |> String.replace(~r/\s+/, " ")
  end

  defp save(socket, attrs),
    do: event(socket, "save", %{"margin" => attrs})

  test "an organization on central gets this page, one on its own accounts the other", ctx do
    assert Index |> mount_live(ctx.admin) |> live_redirect() == "/admin/services/central"

    {:ok, _} = CentralServices.set_source(ctx.operator, ctx.org.id, "own")
    assert Central |> mount_live(ctx.admin) |> live_redirect() == "/admin/services"
  end

  test "a cashier can't open it", %{conn: conn} do
    conn = conn |> log_in_user(user_fixture()) |> get("/admin/services/central")
    assert redirected_to(conn) == "/"
  end

  test "it lists harga usaha, and what isn't set", ctx do
    page = Central |> mount_live(ctx.admin) |> text()
    assert page =~ "Pulsa Contoh"
    assert page =~ "Harga usaha Rp 10.400"
    assert page =~ "Harga usaha mengikuti tagihan"
    assert page =~ "Belum diatur"
    refute page =~ "10.150"
    refute page =~ "Produk baru"
    refute page =~ "Perbarui dari SBI"
  end

  test "one product's margin is set and changed", ctx do
    popup = Central |> mount_live(ctx.admin) |> event("open", %{"id" => ctx.pulsa.id})
    assert text(popup) =~ "Atur untung Pulsa Contoh"
    refute html(popup) =~ "margin[bill_fee]"

    socket = save(popup, %{"margin_type" => "amount", "margin_value" => "1.600"})
    assert flash(socket, :info) == "Untung Pulsa Contoh disimpan."
    page = text(socket)
    assert page =~ "Untung Rp 1.600"
    assert page =~ "Harga jual Rp 12.000"
    refute page =~ "Atur untung Pulsa Contoh"

    again = event(socket, "open", %{"id" => ctx.pulsa.id})
    assert html(again) =~ ~s(value="1.600")
  end

  test "several at once: each kind of product its own amount", ctx do
    socket = mount_live(Central, ctx.admin)
    ids = [to_string(ctx.pulsa.id), to_string(ctx.bill.id)]

    popup = socket |> event("tick", %{"ids" => ids}) |> event("open_ticked")
    assert text(popup) =~ "Atur untung 2 produk"

    socket =
      save(popup, %{"margin_type" => "amount", "margin_value" => "1.600", "bill_fee" => "1.500"})

    assert flash(socket, :info) == "Untung 2 produk disimpan."
    assert text(socket) =~ "Harga usaha + Rp 1.500 per bulan"
    assert length(Services.list_products()) == 2
  end

  test "a wrong or blank amount stays in the popup as typed, saving nothing", ctx do
    popup = Central |> mount_live(ctx.admin) |> event("open", %{"id" => ctx.pulsa.id})

    for {typed, error} <- [
          {"", "wajib diisi"},
          {"1500.00", "tulis seperti 1.500.000"},
          {"-5", "isi tanpa tanda minus"}
        ] do
      socket = save(popup, %{"margin_type" => "amount", "margin_value" => typed})
      assert text(socket) =~ error
      assert html(socket) =~ ~s(value="#{typed}") or typed == ""
    end

    assert Services.list_products() == []
  end

  test "changing the kind of margin clears the amount", ctx do
    popup =
      Central
      |> mount_live(ctx.admin)
      |> event("open", %{"id" => ctx.pulsa.id})
      |> event("change", %{"margin" => %{"margin_type" => "amount", "margin_value" => "1.600"}})

    assert text(popup) =~ "Harga jual Rp 12.000"

    popup =
      event(popup, "change", %{
        "margin" => %{"margin_type" => "percent", "margin_value" => "1.600"}
      })

    refute html(popup) =~ "1.600"
  end

  test "a product is taken off sale and put back", ctx do
    socket =
      Central
      |> mount_live(ctx.admin)
      |> event("open", %{"id" => ctx.pulsa.id})
      |> save(%{"margin_type" => "amount", "margin_value" => "1.600"})
      |> event("sell", %{"id" => ctx.pulsa.id, "on" => "false"})

    assert text(socket) =~ "Tidak dijual"
    assert Services.list_products(active: true) == []

    event(socket, "sell", %{"id" => ctx.pulsa.id, "on" => "true"})
    assert [_] = Services.list_products(active: true)
  end

  test "narrowing the list unticks what is no longer on it", ctx do
    ids = [to_string(ctx.pulsa.id), to_string(ctx.bill.id)]

    popup =
      Central
      |> mount_live(ctx.admin)
      |> event("tick", %{"ids" => ids})
      |> event("filter", %{"search" => "", "category" => "pulsa"})
      |> event("open_ticked")

    assert text(popup) =~ "Atur untung Pulsa Contoh"
  end

  test "the page and the export keep the operator's cost and margin", %{conn: conn} = ctx do
    socket =
      Central
      |> mount_live(ctx.admin)
      |> event("open", %{"id" => ctx.pulsa.id})
      |> save(%{"margin_type" => "amount", "margin_value" => "1.600"})

    refute inspect(socket.assigns, limit: :infinity, printable_limit: :infinity) =~ "10150"

    conn = conn |> log_in_user(ctx.admin) |> get("/admin/services/export.xlsx")
    {:ok, files} = :zip.unzip(response(conn, 200), [:memory])
    xml = Map.new(files, fn {n, c} -> {to_string(n), c} end)["xl/worksheets/sheet1.xml"]
    assert xml =~ "Harga usaha"
    assert xml =~ "<v>10400.00</v>"
    assert xml =~ "<v>12000.00</v>"
    refute xml =~ "10150"
    refute xml =~ "<v>250.00</v>"
  end

  test "the operator is told when a product in use can't be deleted", ctx do
    Central
    |> mount_live(ctx.admin)
    |> event("open", %{"id" => ctx.pulsa.id})
    |> save(%{"margin_type" => "amount", "margin_value" => "1.600"})

    socket =
      PlatformLive.CentralServices
      |> mount_live(ctx.operator, action: :index)
      |> event("delete", %{"id" => ctx.pulsa.id})

    assert flash(socket, :error) == "Produk ini sudah dipakai usaha. Nonaktifkan saja."
  end
end
