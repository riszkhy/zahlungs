defmodule ZahlungsWeb.PlatformLive.BalanceRequestsTest do
  # Not async: the operator's account is one row for the whole platform.
  use ZahlungsWeb.ConnCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.StoresFixtures
  import Zahlungs.TopupRequestsFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Repo, ServiceWallets, TopupRequests}
  alias ZahlungsWeb.PlatformLive.Balances

  setup do
    default_org()
    operator = superadmin_fixture()
    topup_account_fixture(operator)
    {org, admin} = shop("Toko Contoh")
    %{operator: operator, org: org, admin: admin}
  end

  defp shop(name) do
    org = organization_fixture(name: name)
    {org, in_org(org, fn -> org_admin_fixture(store_id: store_fixture().id) end)}
  end

  defp check(ctx, request),
    do: Balances |> mount_live(ctx.operator) |> event("check_request", %{"id" => request.id})

  defp review(socket, amount, reason \\ "") do
    event(socket, "review_approval", %{"approval" => %{"amount" => amount, "reason" => reason}})
  end

  defp balance?(org, number), do: Decimal.equal?(ServiceWallets.balance(org.id), number)

  defp request(org), do: org.id |> TopupRequests.list_for() |> hd()

  defp text(socket) do
    socket |> html() |> String.replace(~r/<[^>]*>/, " ") |> String.replace(~r/\s+/, " ")
  end

  defp position(text, part), do: text |> :binary.match(part) |> elem(0)

  test "the list shows what waits, oldest first, and follows new ones", ctx do
    {_other, stranger} = shop("Kedai Contoh")
    topup_request_fixture(ctx.admin, "1111000")
    socket = mount_live(Balances, ctx.operator, connected: true)
    before = length(socket.assigns.pending)

    topup_request_fixture(stranger, "2222000")
    assert_received {:topup_requests_changed, id}
    socket = info(socket, {:topup_requests_changed, id})

    page = text(socket)
    assert length(socket.assigns.pending) == before + 1
    assert page =~ "Pengajuan (#{before + 1})"
    assert socket.assigns.page_title == "(#{before + 1}) Saldo usaha"
    assert position(page, "Rp 1.111.000") < position(page, "Rp 2.222.000")
    assert page =~ "Kedai Contoh"
  end

  test "approving shows the proof, then before and after, and adds the money once", ctx do
    request = topup_request_fixture(ctx.admin, "1000000", "dari kas")
    socket = check(ctx, request)

    page = html(socket)
    assert page =~ "/platform/balance-requests/#{request.id}/proof"
    assert page =~ ~s(value="1.000.000")
    assert page =~ "dari kas"
    assert page =~ ctx.admin.email

    socket = socket |> event("confirm_approval") |> review("1.000.000")
    assert text(socket) =~ "Saldo sebelum Rp 0"
    assert text(socket) =~ "Saldo sesudah Rp 1.000.000"
    assert balance?(ctx.org, 0)

    socket = event(socket, "confirm_approval")

    assert flash(socket, :info) ==
             "Pengajuan Toko Contoh disetujui, saldo ditambah Rp 1.000.000."

    refute html(socket) =~ "request-#{request.id}"
    event(socket, "confirm_approval")
    assert balance?(ctx.org, 1_000_000)
    assert ServiceWallets.count_entries(ctx.org.id) == 1
  end

  test "a confirmation right after the review does nothing yet", ctx do
    Application.put_env(:zahlungs, :confirm_pause_ms, 60_000)
    on_exit(fn -> Application.put_env(:zahlungs, :confirm_pause_ms, 0) end)

    socket =
      ctx
      |> check(topup_request_fixture(ctx.admin))
      |> review("1.000.000")
      |> event("confirm_approval")
      |> event("close_check", %{"step" => "form"})

    assert text(socket) =~ "Saldo sesudah"
    assert balance?(ctx.org, 0)
  end

  test "another amount needs a reason; what was typed stays", ctx do
    socket = check(ctx, topup_request_fixture(ctx.admin))

    socket = review(socket, "450.000")
    assert html(socket) =~ "isi alasan bila jumlahnya diubah"
    assert html(socket) =~ ~s(value="450.000")

    for {amount, error} <- [
          {"1500000.00", "tulis seperti 1.500.000"},
          {"0", "harus lebih dari 0"},
          {"", "isi jumlahnya"}
        ],
        do: assert(socket |> review(amount, "x") |> html() =~ error)

    assert socket |> review("450.000", String.duplicate("a", 201)) |> html() =~
             "paling panjang 200 karakter"

    reviewed = review(socket, "450.000", "yang masuk segitu")
    assert text(reviewed) =~ "Rp 450.000"
    assert reviewed |> event("back_approval") |> html() =~ "yang masuk segitu"

    event(reviewed, "confirm_approval")
    assert balance?(ctx.org, 450_000)
    assert request(ctx.org).decision_note == "yang masuk segitu"
  end

  test "rejecting needs a reason and leaves the balance", ctx do
    socket = ctx |> check(topup_request_fixture(ctx.admin)) |> event("start_rejection")

    socket = event(socket, "reject_request", %{"reason" => " "})
    assert html(socket) =~ "isi alasan penolakan"
    assert request(ctx.org).status == "pending"

    socket = event(socket, "reject_request", %{"reason" => "uang belum masuk"})
    assert flash(socket, :info) == "Pengajuan Toko Contoh ditolak."
    assert %{status: "rejected", decision_note: "uang belum masuk"} = request(ctx.org)
    assert balance?(ctx.org, 0)
  end

  test "decided meanwhile: told so, whether the page heard of it or not", ctx do
    request = topup_request_fixture(ctx.admin)
    socket = ctx |> check(request) |> review("1.000.000")
    {:ok, _} = TopupRequests.cancel(ctx.admin, request.id)

    for late <- [
          event(socket, "confirm_approval"),
          info(socket, {:topup_requests_changed, ctx.org.id}),
          event(socket, "check_request", %{"id" => "#{request.id}"})
        ] do
      assert flash(late, :error) == "Pengajuan ini sudah diputuskan."
      refute text(late) =~ "Saldo sesudah"
      refute html(late) =~ "request-#{request.id}"
    end

    assert balance?(ctx.org, 0)
  end

  test "someone else's change leaves an open popup alone, but moves its balance", ctx do
    socket = ctx |> check(topup_request_fixture(ctx.admin)) |> review("1.000.000")
    {:ok, _} = ServiceWallets.top_up(ctx.operator, ctx.org.id, %{"amount" => "20000"})

    socket = info(socket, {:service_wallet_changed, ctx.org.id})
    assert text(socket) =~ "Saldo sebelum Rp 20.000"
    assert text(socket) =~ "Saldo sesudah Rp 1.020.000"

    socket = info(socket, {:topup_requests_changed, 1})
    assert text(socket) =~ "Saldo sesudah Rp 1.020.000"
  end

  test "a suspended organization can only be refused", ctx do
    request = topup_request_fixture(ctx.admin)
    reviewed = ctx |> check(request) |> review("1.000.000")
    ctx.org |> Ecto.Changeset.change(status: "suspended") |> Repo.update!()

    late = event(reviewed, "confirm_approval")
    assert flash(late, :error) == "Usaha ini tidak aktif, saldonya tidak bisa ditambah."

    socket = check(ctx, request)
    refute html(socket) =~ "approval-form"
    assert html(socket) =~ "Tolak"

    socket
    |> event("start_rejection")
    |> event("reject_request", %{"reason" => "usaha ditangguhkan"})

    assert request(ctx.org).status == "rejected"
  end

  test "an organization's page shows its own requests, decided ones too", ctx do
    {_other, stranger} = shop("Kedai Contoh")
    topup_request_fixture(stranger, "2222000")
    done = topup_request_fixture(ctx.admin, "3333000")
    {:ok, _} = TopupRequests.reject(ctx.operator, done.id, "uang belum masuk")
    waiting = topup_request_fixture(ctx.admin, "1111000")

    socket =
      mount_live(Balances, ctx.operator, action: :show, params: %{"id" => "#{ctx.org.id}"})

    page = html(socket)
    assert page =~ "Rp 1.111.000"
    assert page =~ "Rp 3.333.000"
    assert page =~ "uang belum masuk"
    refute page =~ "Rp 2.222.000"

    socket =
      socket
      |> event("check_request", %{"id" => waiting.id})
      |> review("1.111.000")
      |> event("confirm_approval")

    assert text(socket) =~ "+Rp 1.111.000"
    assert html(socket) =~ "Disetujui"
  end

  test "the list links to the account, and says when requests are closed", ctx do
    hint = "Belum ada rekening tujuan, jadi usaha belum bisa mengajukan isi saldo."
    page = Balances |> mount_live(ctx.operator) |> html()
    assert page =~ ~s(href="/platform/balances/account")
    refute page =~ hint

    topup_account_fixture(ctx.operator, nil)
    assert Balances |> mount_live(ctx.operator) |> html() =~ hint
  end
end
