defmodule ZahlungsWeb.PlatformLive.CentralReconcileTest do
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
  alias ZahlungsWeb.PlatformLive.CentralReconcile, as: Page

  @path "/platform/services/reconcile"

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
    {:ok, _} = ServiceWallets.top_up(operator, org.id, %{"amount" => "20800"})
    cashier = user_on_shift_fixture()
    [product] = Services.list_products()
    StubClient.expect("topup", {:error, :timeout})

    {:ok, service} =
      Services.record(cashier, product.id, %{
        "customer_ref" => "081200000000",
        "payment_method" => "cash",
        "amount_paid" => "12000"
      })

    {:ok, service} = Services.apply_result(service.id, %{status: :success})
    %{operator: operator, admin: admin, org: org, cashier: cashier, service: service}
  end

  defp history(rows) do
    rows =
      for {ref, status} <- rows,
          do: %{"ref_1" => ref, "status" => status, "total_payment" => 10_150, "msg" => "SN:1."}

    StubClient.respond("history", fn _body -> {:ok, 200, %{"data" => rows}} end)
  end

  defp report(ctx) do
    Page
    |> mount_live(ctx.operator, connected: true)
    |> event("reconcile", %{"date" => Date.to_iso8601(LocalTime.today())})
    |> async(:reconcile)
  end

  test "is for the platform operator only", %{conn: conn} = ctx do
    assert conn |> get(@path) |> redirected_to() == "/users/log_in"

    for user <- [ctx.cashier, ctx.admin],
        do: assert(build_conn() |> log_in_user(user) |> get(@path) |> redirected_to() == "/")

    page = build_conn() |> log_in_user(ctx.operator) |> get(@path) |> html_response(200)
    assert page =~ "Cocokkan"
    assert Enum.map(StubClient.requests(), &elem(&1, 0)) == ["topup"]
  end

  test "asks SBI on Cocokkan only, once, and says what went wrong", ctx do
    history([])
    page = mount_live(Page, ctx.operator, connected: true)
    asked = event(page, "reconcile", %{"date" => Date.to_iso8601(LocalTime.today())})
    assert html(asked) =~ "Mengambil riwayat dari SBI"
    again = event(asked, "reconcile", %{"date" => Date.to_iso8601(LocalTime.today())})
    assert again |> async(:reconcile) |> html() =~ "Hanya di Zahlungs"
    assert Enum.count(StubClient.requests(), &(elem(&1, 0) == "history")) == 1

    for date <- ["abc", nil],
        do: assert(page |> event("reconcile", %{"date" => date}) |> html() =~ "belum terjadi")

    tomorrow = Date.to_iso8601(Date.add(LocalTime.today(), 1))
    refused = page |> event("reconcile", %{"date" => tomorrow}) |> async(:reconcile)
    assert html(refused) =~ "belum terjadi"

    {:noreply, crashed} = Page.handle_async(:reconcile, {:exit, :boom}, asked)
    assert html(crashed) =~ "Riwayat SBI belum bisa diambil, coba lagi."
  end

  test "a conflict's popup corrects, and its row becomes Cocok", ctx do
    history([{ctx.service.ref_id, 11}])
    page = report(ctx)
    assert html(page) =~ "Toko Contoh"
    assert html(page) =~ "Bertentangan"
    assert html(page) =~ "Koreksi status"

    page = event(page, "act", %{"id" => ctx.service.id, "action" => "correct_failed"})
    assert html(page) =~ ~r/kembali ke\s+Toko Contoh/
    page = event(page, "confirm_act", %{"reason" => "gagal di SBI"})
    assert [%{kind: :matched}] = page.assigns.rows
    assert page.assigns.summary.counts.matched == 1
    assert Repo.get!(Transaction, ctx.service.id).status == "failed"
    assert Decimal.to_integer(ServiceWallets.balance(ctx.org.id)) == 20_800
  end

  test "a row is asked again in place", ctx do
    history([])
    page = report(ctx)
    assert html(page) =~ "Cek status"
    answer = %{"status" => 1, "total_payment" => "10150", "msg" => "SN:1."}

    StubClient.expect(
      "status",
      {:ok, 200, %{"status" => "success", "code" => 200, "data" => answer}}
    )

    page = event(page, "recheck", %{"index" => 0})
    assert flash(page, :info) == "Sudah cocok dengan SBI."
    for index <- [9, "x", nil], do: assert(event(page, "recheck", %{"index" => index}))
  end

  test "a transaction through an organization's own account is named, without a button", ctx do
    Repo.update_all(where(Transaction, id: ^ctx.service.id), set: [source: "own"])
    history([{ctx.service.ref_id, 1}])
    page = report(ctx)
    assert html(page) =~ "Lewat akun usaha"
    refute html(page) =~ "Semua transaksi cocok"
    rendered = page |> event("filter_kind", %{"kind" => "own_account"}) |> html()
    assert rendered =~ ctx.service.ref_id
    refute rendered =~ "Koreksi status"
    refute rendered =~ "Cek status"
    assert event(page, "filter_kind", %{"kind" => "x"})
  end

  test "a row whose action is gone is brought up to date", ctx do
    {:ok, _} = Services.apply_result(ctx.service.id, %{status: :refunded})
    history([{ctx.service.ref_id, 1}])
    page = report(ctx)
    operator = ctx.operator
    {:ok, failed} = CentralDesk.act(operator, ctx.service.id, "refund")
    {:ok, _} = Services.confirm_refund(failed, ctx.cashier)

    page = event(page, "act", %{"id" => ctx.service.id, "action" => "refund"})
    assert flash(page, :error) == "Status transaksi sudah berubah."
    assert [%{kind: :conflict, ours: %{status: "failed"}}] = page.assigns.rows
    refute html(page) =~ "Jadikan gagal"
  end

  test "opens on the day in the address, without asking SBI", ctx do
    open = fn params -> mount_live(Page, ctx.operator, params: params).assigns.date end
    yesterday = Date.to_iso8601(Date.add(LocalTime.today(), -1))
    assert open.(%{"tanggal" => "2020-01-15"}) == "2020-01-15"
    for wrong <- ["abc", "", %{"a" => "b"}], do: assert(open.(%{"tanggal" => wrong}) == yesterday)
    assert open.(%{}) == yesterday
    refute Enum.any?(StubClient.requests(), fn request -> inspect(request) =~ "history" end)
  end
end
