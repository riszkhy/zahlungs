defmodule ZahlungsWeb.PlatformLive.CentralTransactionsTest do
  # Not async: the operator's products and account are the whole platform's.
  use ZahlungsWeb.ConnCase, async: false

  import Ecto.Query
  import Zahlungs.AccountsFixtures
  import Zahlungs.CentralServicesFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Accounts, CentralServices, Repo, Services, ServiceWallets}
  alias Zahlungs.Services.{CentralCatalog, Transaction}
  alias Zahlungs.Services.Provider.Sbi.StubClient
  alias ZahlungsWeb.PlatformLive.CentralTransactions, as: Page

  @path "/platform/services/transactions"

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
    %{operator: operator, admin: admin, org: org, cashier: user_on_shift_fixture()}
  end

  # Waiting for SBI, recorded that many minutes ago. The pages leave the test
  # process in no organization, as the operator is.
  defp waiting(ctx, minutes), do: in_org(ctx.org, fn -> sell(ctx, minutes) end)

  defp sell(ctx, minutes) do
    StubClient.expect("topup", {:error, :timeout})
    [product] = Services.list_products()

    {:ok, service} =
      Services.record(ctx.cashier, product.id, %{
        "customer_ref" => "081200000000",
        "payment_method" => "cash",
        "amount_paid" => "12000"
      })

    at = NaiveDateTime.add(service.inserted_at, -60 * minutes)
    Repo.update_all(where(Transaction, id: ^service.id), set: [inserted_at: at])
    service
  end

  defp in_review(ctx) do
    service = waiting(ctx, 0)
    {:ok, _} = Services.apply_result(service.id, %{status: :success})
    {:ok, _} = Services.apply_result(service.id, %{status: :refunded, message: "kata SBI"})
    service
  end

  defp open(ctx, params \\ %{}), do: mount_live(Page, ctx.operator, params: params)

  defp act(socket, service, action),
    do: event(socket, "act", %{"id" => service.id, "action" => action})

  defp status(service), do: Repo.get!(Transaction, service.id).status
  defp balance(ctx), do: Decimal.to_integer(ServiceWallets.balance(ctx.org.id))

  test "is for the platform operator only", %{conn: conn} = ctx do
    assert conn |> get(@path) |> redirected_to() == "/users/log_in"

    for user <- [ctx.cashier, ctx.admin],
        do: assert(build_conn() |> log_in_user(user) |> get(@path) |> redirected_to() == "/")

    for path <- [@path, @path <> "?bagian=semua"] do
      page = build_conn() |> log_in_user(ctx.operator) |> get(path) |> html_response(200)
      assert page =~ "Perlu ditangani"
    end
  end

  test "lists what needs a hand, with the buttons of each kind", ctx do
    assert html(open(ctx)) =~ "Tidak ada yang perlu ditangani."

    in_review(ctx)
    rendered = html(open(ctx))

    for text <- ["Bertentangan", "Toko Contoh", "Pulsa Contoh", "0812 0000 0000", "kata SBI"],
        do: assert(rendered =~ text)

    assert rendered =~ "Jadikan gagal"
    assert rendered =~ "Biarkan berhasil"
    refute rendered =~ "Cek status SBI"

    waiting(ctx, 14)
    rendered = html(open(ctx))

    for text <- ["Terlalu lama", "14 menit", "Cek status SBI", "Tandai berhasil", "Tandai gagal"],
        do: assert(rendered =~ text)

    assert rendered =~ "Perlu ditangani (2)"
  end

  test "asks first, naming the organization and the money; then does it once", ctx do
    service = in_review(ctx)
    page = ctx |> open() |> act(service, "refund")
    rendered = html(page)
    assert rendered =~ ~r/Saldo usaha Rp\s?10\.400\s+kembali ke\s+Toko Contoh/
    assert rendered =~ ~r/Uang pelanggan Rp\s?12\.000\s+menunggu dikembalikan kasir/
    assert status(service) == "success"

    assert page |> event("cancel_act") |> html() =~ "Biarkan berhasil"
    refute page |> event("cancel_act") |> event("confirm_act") |> flash(:info)
    assert status(service) == "success"

    page = event(page, "confirm_act")
    assert flash(page, :info) =~ "Status menjadi Gagal"
    assert status(service) == "failed"
    assert balance(ctx) == 20_800
    assert html(page) =~ "Tidak ada yang perlu ditangani."
    refute page |> event("confirm_act") |> flash(:info)
  end

  test "a correction to success tells a balance that goes below zero", ctx do
    service = waiting(ctx, 0)
    {:ok, _} = Services.apply_result(service.id, %{status: :failed})
    attrs = %{"amount" => "-20800", "note" => "uji"}
    {:ok, _} = ServiceWallets.correct(ctx.operator, ctx.org.id, attrs)

    page = ctx |> open(%{"bagian" => "semua"}) |> act(service, "correct_success")
    assert html(page) =~ ~r/dipotong Rp\s?10\.400\s+lagi/
    assert html(page) =~ ~r/Saldonya menjadi −Rp\s?10\.400/
    assert html(page) =~ "Terlihat oleh usaha"
  end

  test "a missing reason keeps the popup and what was typed", ctx do
    service = waiting(ctx, 11)
    page = ctx |> open() |> act(service, "mark_failed")
    page = event(page, "confirm_act", %{"reason" => "  "})
    assert html(page) =~ "Alasan wajib diisi"
    assert status(service) == "processing"

    long = String.duplicate("1", 65)
    page = page |> act(service, "mark_success") |> event("confirm_act", %{"token_sn" => long})
    assert html(page) =~ long
    assert html(page) =~ "SN terlalu panjang"
  end

  test "a service that changed meanwhile closes the popup and says so", ctx do
    service = waiting(ctx, 0)
    {:ok, failed} = Services.apply_result(service.id, %{status: :failed})
    page = ctx |> open(%{"bagian" => "semua"}) |> act(service, "correct_success")
    {:ok, _} = Services.confirm_refund(failed, ctx.cashier)

    page = event(page, "confirm_act", %{"reason" => "uji"})
    assert flash(page, :error) == "Status transaksi sudah berubah."
    assert page.assigns.acting == nil
    assert status(service) == "failed"
    page = act(page, service, "correct_success")
    assert flash(page, :error) == "Status transaksi sudah berubah."
  end

  test "Semua filters and pages, and ignores what it doesn't know", ctx do
    first = waiting(ctx, 0)
    second = in_review(ctx)
    page = open(ctx, %{"bagian" => "semua"})
    assert html(page) =~ first.code and html(page) =~ second.code
    today = Date.to_iso8601(Zahlungs.LocalTime.today())

    filter = fn changes ->
      base = %{"from" => today, "to" => today, "organization" => "#{ctx.org.id}"}
      page |> event("filter", Map.merge(base, changes)) |> html()
    end

    rendered = filter.(%{"status" => "success"})
    assert rendered =~ second.code
    refute rendered =~ first.code
    rendered = filter.(%{"q" => first.code})
    assert rendered =~ first.code
    refute rendered =~ second.code
    assert filter.(%{"from" => "abc"}) =~ "Pilih rentang tanggal yang valid."
    assert filter.(%{"organization" => "abc"}) =~ first.code

    for to <- [99, "99", "abc", -1], do: assert(page |> event("page", %{"to" => to}) |> html())

    for params <- [
          %{"id" => "abc", "action" => "keep"},
          %{"id" => first.id, "action" => "x"},
          %{}
        ],
        do: assert(event(page, "act", params).assigns.acting == nil)
  end

  test "Cek status SBI answers in place; one never sent has no such button", ctx do
    service = waiting(ctx, 12)
    answer = %{"status" => 1, "ref_2" => "S1", "total_payment" => "10150", "msg" => "SN:123."}

    StubClient.expect(
      "status",
      {:ok, 200, %{"status" => "success", "code" => 200, "data" => answer}}
    )

    page = ctx |> open() |> event("recheck", %{"id" => service.id})
    assert flash(page, :info) =~ "berhasil"
    assert status(service) == "success"

    unsent = waiting(ctx, 12)
    Repo.update_all(where(Transaction, id: ^unsent.id), set: [sent_at: nil])
    page = open(ctx)
    refute html(page) =~ "Cek status SBI"
    assert html(page) =~ "Tandai gagal"
    assert html(page) =~ "Belum terkirim ke SBI"
    assert page |> act(unsent, "mark_success") |> html() =~ "tidak akan dikirim lagi"
    assert page |> event("recheck", %{"id" => unsent.id}) |> flash(:error)
  end

  test "follows changes, and looks again each minute", ctx do
    page = mount_live(Page, ctx.operator, connected: true)
    service = in_review(ctx)
    id = service.id
    assert_received {:service_changed, ^id}
    assert page |> info({:service_changed, id}) |> html() =~ service.code
    assert page |> info(:tick) |> html() =~ service.code
  end

  test "Layanan pusat says how many wait", ctx do
    count = fn ->
      ZahlungsWeb.PlatformLive.CentralServices |> mount_live(ctx.operator) |> html()
    end

    refute count.() =~ "Transaksi ("
    in_review(ctx)
    waiting(ctx, 11)
    assert count.() =~ "Transaksi (2)"
  end
end
