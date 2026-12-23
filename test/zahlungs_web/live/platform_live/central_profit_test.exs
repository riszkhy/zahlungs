defmodule ZahlungsWeb.PlatformLive.CentralProfitTest do
  # Not async: the operator's products and account are the whole platform's.
  use ZahlungsWeb.ConnCase, async: false

  import Ecto.Query
  import Zahlungs.AccountsFixtures
  import Zahlungs.CentralServicesFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Accounts, CentralServices, LocalTime, Repo, Services, ServiceWallets}
  alias Zahlungs.Services.{CentralCatalog, CentralDesk, Transaction}
  alias Zahlungs.Services.Provider.Sbi.StubClient
  alias ZahlungsWeb.PlatformLive.CentralProfit, as: Page

  @path "/platform/services/profit"
  # A day of its own, so nothing else in the database is in the report.
  @day %{"from" => "2020-01-15", "to" => "2020-01-15"}

  setup do
    clear_central_services()
    org = default_org()

    Repo.update_all(from(o in "organizations", where: o.id == ^org.id),
      set: [name: "Toko Contoh"]
    )

    operator = superadmin_fixture()
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    central_account_fixture(operator)
    {:ok, _} = CentralServices.set_source(operator, org.id, "central")
    central = central_product_fixture(operator, %{"name" => "Pulsa Contoh"})
    margins = %{"margin_type" => "amount", "margin_value" => "1600", "price_rounding" => "0"}
    {:ok, 1} = CentralCatalog.set_margins(admin, [central.id], margins)
    {:ok, _} = ServiceWallets.top_up(operator, org.id, %{"amount" => "500000"})
    %{operator: operator, admin: admin, org: org, cashier: user_on_shift_fixture()}
  end

  # Harga usaha 10.400, modal SBI 10.150, on @day.
  defp sold(ctx, changes \\ []) do
    in_org(ctx.org, fn ->
      StubClient.expect("topup", {:error, :timeout})
      [product] = Services.list_products()

      {:ok, service} =
        Services.record(ctx.cashier, product.id, %{
          "customer_ref" => "081200000000",
          "payment_method" => "cash",
          "amount_paid" => "12000"
        })

      {:ok, service} = Services.apply_result(service.id, %{status: :success})
      changes = Keyword.put_new(changes, :inserted_at, ~N[2020-01-15 05:00:00])
      Repo.update_all(where(Transaction, id: ^service.id), set: changes)
      service
    end)
  end

  defp open(ctx, params \\ @day), do: mount_live(Page, ctx.operator, params: params)

  defp text(socket) do
    socket |> html() |> String.replace(~r/<[^>]*>/, " ") |> String.replace(~r/\s+/, " ")
  end

  test "is for the platform operator only, and Layanan pusat links to it", %{conn: conn} = ctx do
    assert conn |> get(@path) |> redirected_to() == "/users/log_in"

    for user <- [ctx.admin, ctx.cashier],
        do: assert(build_conn() |> log_in_user(user) |> get(@path) |> redirected_to() == "/")

    operator = fn path ->
      build_conn() |> log_in_user(ctx.operator) |> get(path) |> html_response(200)
    end

    assert operator.(@path) =~ "Laporan untung"
    assert operator.("/platform/services") =~ ~s(href="#{@path}")
  end

  test "opens on this month, and the dates are kept in the address", ctx do
    socket = open(ctx, %{})
    today = LocalTime.today()
    assert socket.assigns.from == today |> Date.beginning_of_month() |> Date.to_iso8601()
    assert socket.assigns.to == Date.to_iso8601(today)

    assert socket |> event("filter", @day) |> live_redirect() ==
             "#{@path}?from=2020-01-15&to=2020-01-15"

    assert open(ctx).assigns.from == "2020-01-15"
  end

  test "shows the figures, per organization and per category", ctx do
    sold(ctx)
    sold(ctx)
    page = text(open(ctx))
    assert page =~ "Harga usaha Rp 20.800"
    assert page =~ "Modal SBI Rp 20.300"
    assert page =~ "Untung Rp 500"
    assert page =~ "2 transaksi"
    assert page =~ "Toko Contoh"
    assert page =~ "Pulsa"
    refute page =~ "belum tercatat"
    refute page =~ "digagalkan"
    refute page =~ "bertentangan"
    refute html(open(ctx)) =~ "text-error"
  end

  test "a loss stands out", ctx do
    sold(ctx, provider_cost: 10_600)
    assert text(open(ctx)) =~ "-Rp 200"
    assert html(open(ctx)) =~ "text-error"
  end

  test "what isn't in the sum is told, with where to look, also when nothing is", ctx do
    assert text(open(ctx)) =~ "Belum ada layanan berhasil pada rentang ini."

    sold(ctx, provider_cost: nil)
    failed = sold(ctx)
    {:ok, _} = CentralDesk.act(ctx.operator, failed.id, "correct_failed", %{"reason" => "uji"})
    review = sold(ctx, status: "failed")
    Repo.update_all(where(Transaction, id: ^review.id), set: [review_reason: "uji"])

    socket = open(ctx)
    page = text(socket)
    assert page =~ "Belum ada layanan berhasil pada rentang ini."
    assert page =~ "1 transaksi berhasil belum tercatat modalnya, jadi tidak dihitung."
    assert page =~ "1 layanan digagalkan lewat keputusan"
    assert page =~ "rugi sampai Rp 10.150"
    assert page =~ "1 layanan bertentangan dengan jawaban SBI"
    assert html(socket) =~ ~s(href="/platform/services/reconcile?tanggal=2020-01-15")
    assert page =~ "15 Jan 2020"
    assert html(socket) =~ ~s(href="/platform/services/transactions")
  end

  test "without anything left out there are no notes", ctx do
    refute html(open(ctx)) =~ "profit-notes"
  end

  test "dates that are no range say so, without figures", ctx do
    sold(ctx)

    for wrong <- [
          %{"from" => "2020-01-16", "to" => "2020-01-15"},
          %{"from" => "abc", "to" => "2020-01-15"},
          %{"from" => "", "to" => ""},
          %{"from" => "-0001-01-01", "to" => "2020-01-15"},
          %{"from" => %{"a" => "b"}, "to" => ["x"]}
        ] do
      page = text(open(ctx, wrong))
      assert page =~ "Pilih rentang tanggal yang valid."
      refute page =~ "Rp"
      assert open(ctx) |> event("filter", wrong) |> live_redirect() =~ @path
    end
  end

  test "an organization never reads the operator's cost or profit", ctx do
    sold(ctx, inserted_at: NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second))

    for path <- ["/admin/service-balance", "/services/history", "/reports/services", "/home"] do
      page = build_conn() |> log_in_user(ctx.admin) |> get(path) |> html_response(200)
      refute page =~ "Modal SBI"
      refute page =~ "10.150"
    end
  end
end
