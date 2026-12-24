defmodule ZahlungsWeb.ServiceWalletLiveTest do
  # Not async: new wallets take gap locks the sandbox holds until the test ends.
  use ZahlungsWeb.ConnCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.CentralServicesFixtures
  import Zahlungs.StoresFixtures
  import Zahlungs.TopupRequestsFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Accounts, Repo, ServiceWallets, TopupRequests}
  alias Zahlungs.Organizations.Organization
  alias ZahlungsWeb.ServiceWalletLive

  defp admin do
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    admin
  end

  defp top_up!(operator, org, amount, note) do
    {:ok, entry} =
      ServiceWallets.top_up(operator, org.id, %{"amount" => amount, "note" => note})

    entry
  end

  test "is for admins only, and the menu and the deposit page link to it", %{conn: conn} do
    {admin, cashier} = {admin(), user_fixture()}
    path = "/admin/service-balance"

    assert conn |> get(path) |> redirected_to() == "/users/log_in"
    assert build_conn() |> log_in_user(cashier) |> get(path) |> redirected_to() == "/"

    page = build_conn() |> log_in_user(admin) |> get(path) |> html_response(200)
    assert page =~ ~r/href="#{path}"[^>]*>\s*Saldo layanan/
    refute page =~ ~r/>\s*Deposit\s*</

    assert build_conn() |> log_in_user(admin) |> get("/admin/deposits") |> html_response(200) =~
             ~s(href="#{path}")
  end

  test "without central services or an account, says who starts them" do
    page = ServiceWalletLive |> mount_live(admin()) |> html()

    assert page =~ "Layanan belum diaktifkan untuk usaha Anda. Hubungi pengelola Zahlungs."
    refute page =~ "/admin/deposits"
  end

  test "without entries says so, and that services don't use the balance yet" do
    admin = admin()
    Zahlungs.ServicesFixtures.deposit_account_fixture()
    page = ServiceWalletLive |> mount_live(admin) |> html()

    assert page =~ ~r/href="\/admin\/deposits"[^>]*>\s*Akun deposit sendiri/

    assert page =~ "Belum ada saldo."

    assert page =~
             "Saldo ini belum dipakai untuk layanan. Layanan masih memotong akun deposit Anda sendiri."
  end

  test "shows the balance and entries without the operator's email, and follows changes" do
    operator = superadmin_fixture()
    admin = admin()
    org = default_org()
    top_up!(operator, org, "1250000", "catatan-satu")

    socket = mount_live(ServiceWalletLive, admin, connected: true)
    page = html(socket)
    assert page =~ "Rp 1.250.000"
    assert page =~ "catatan-satu"
    assert page =~ "Pengelola Zahlungs"
    refute page =~ operator.email
    refute page =~ "Belum ada saldo."

    top_up!(operator, org, "750000", "catatan-dua")
    id = org.id
    assert_received {:service_wallet_changed, ^id}
    page = socket |> info({:service_wallet_changed, id}) |> html()
    assert page =~ "Rp 2.000.000"
    assert page =~ "catatan-dua"
  end

  test "a service's entries name it, and nobody as their recorder" do
    clear_central_services()
    org = default_org()
    operator = superadmin_fixture()
    central_account_fixture(operator)
    {:ok, _} = Zahlungs.CentralServices.set_source(operator, org.id, "central")

    for {kind, amount} <- [{"service", -10_400}, {"service_return", 10_400}] do
      Zahlungs.Repo.insert!(%ServiceWallets.Entry{
        organization_id: org.id,
        kind: kind,
        amount: Decimal.new(amount),
        balance_after: Decimal.new(0),
        note: "KODE-1 · Pulsa Contoh"
      })
    end

    page = ServiceWalletLive |> mount_live(admin()) |> html()
    assert page =~ "Layanan gagal, saldo kembali"
    assert page =~ "KODE-1 · Pulsa Contoh"
    refute page =~ "Pengelola Zahlungs"
    refute page =~ "belum dipakai untuk layanan"
  end

  test "never shows another organization's, whatever the params say" do
    admin = admin()
    other = organization_fixture()
    top_up!(superadmin_fixture(), other, "7000", "milik usaha lain")

    page =
      ServiceWalletLive
      |> mount_live(admin, params: %{"organization_id" => "#{other.id}", "id" => "#{other.id}"})
      |> html()

    refute page =~ "milik usaha lain"
    assert page =~ "Belum ada saldo."
  end

  test "entries are paged by 25" do
    operator = superadmin_fixture()
    admin = admin()
    for n <- 1..26, do: top_up!(operator, default_org(), "1000", "catatan-#{n}.")

    socket = mount_live(ServiceWalletLive, admin)
    refute html(socket) =~ "catatan-1."
    assert socket |> event("page", %{"to" => 2}) |> html() =~ "catatan-1."
  end

  describe "asking for a top-up" do
    setup do
      default_org()
      operator = superadmin_fixture()
      topup_account_fixture(operator)
      %{operator: operator, admin: admin()}
    end

    # As after a picked photo was uploaded: LiveDriver has no uploads.
    defp with_proof(socket), do: Phoenix.Component.assign(socket, :pending_proof, proof())

    defp ask(socket, amount, note \\ "") do
      event(socket, "submit_request", %{"request" => %{"amount" => amount, "note" => note}})
    end

    defp requests, do: TopupRequests.list_for(default_org().id)

    test "is closed without an account to transfer to", ctx do
      topup_account_fixture(ctx.operator, nil)
      socket = mount_live(ServiceWalletLive, ctx.admin)
      refute html(socket) =~ "Ajukan isi saldo"

      socket = event(socket, "open_request")
      assert flash(socket, :error) == "Pengajuan isi saldo sedang ditutup pengelola."
      refute html(socket) =~ "request-form"
    end

    test "shows where to transfer to, records the request once, and lists it", ctx do
      socket = mount_live(ServiceWalletLive, ctx.admin)
      assert html(socket) =~ "Ajukan isi saldo"

      socket = event(socket, "open_request")
      page = html(socket)
      assert page =~ "Bank Contoh"
      assert page =~ ~s(data-copy="1234567890")
      assert page =~ "a.n. Pengelola Contoh"

      socket = socket |> with_proof() |> ask("1.000.000", "dari kas")

      assert flash(socket, :info) ==
               "Pengajuan Rp 1.000.000 dikirim. Saldo bertambah setelah disetujui."

      page = html(socket)
      refute page =~ "request-form"
      assert page =~ "Menunggu"
      assert page =~ "dari kas"

      assert [request] = requests()
      assert page =~ "/admin/service-balance/requests/#{request.id}/proof"

      socket |> with_proof() |> ask("1.000.000")
      assert length(requests()) == 1
    end

    test "what is wrong is shown, and nothing typed or picked is lost", ctx do
      open = ServiceWalletLive |> mount_live(ctx.admin) |> event("open_request")

      socket = ask(open, "1.000", "dari kas")
      assert html(socket) =~ "Pilih foto bukti transfer."

      for {amount, error} <- [
            {"", "isi jumlahnya"},
            {"1500000.00", "tulis seperti 1.500.000"},
            {"-5.000", "isi tanpa tanda minus"}
          ] do
        socket = open |> with_proof() |> ask(amount, "dari kas")
        page = html(socket)
        assert page =~ error
        assert page =~ "dari kas"
        assert page =~ "Foto bukti sudah dipilih."
        assert socket.assigns.pending_proof == proof()
      end

      socket = open |> Phoenix.Component.assign(:pending_proof, "%PDF") |> ask("1.000")
      assert html(socket) =~ "Bukti harus foto JPG, PNG atau WebP."
      assert is_nil(socket.assigns.pending_proof)
      assert requests() == []
    end

    test "the account cleared meanwhile closes the form", ctx do
      socket = ServiceWalletLive |> mount_live(ctx.admin) |> event("open_request")
      topup_account_fixture(ctx.operator, nil)
      socket = socket |> with_proof() |> ask("1.000")
      assert flash(socket, :error) == "Pengajuan isi saldo sedang ditutup pengelola."
      refute html(socket) =~ "request-form"
      refute html(socket) =~ "Ajukan isi saldo"
    end

    test "keeps the account that was shown when another is set meanwhile", ctx do
      socket = ServiceWalletLive |> mount_live(ctx.admin) |> event("open_request")
      topup_account_fixture(ctx.operator, {"Bank Lain", "9876543210", "Pengelola Contoh"})
      socket |> with_proof() |> ask("1.000")
      assert [%{transfer_to: "Bank Contoh 1234567890" <> _}] = requests()
    end

    test "a proof that can't be stored keeps the popup and all in it", ctx do
      Zahlungs.StubS3.turn_on()
      Zahlungs.StubS3.fail(:put)
      open = ServiceWalletLive |> mount_live(ctx.admin) |> event("open_request")

      ExUnit.CaptureLog.capture_log(fn ->
        send(self(), open |> with_proof() |> ask("1.000.000", "dari kas"))
      end)

      assert_received %Phoenix.LiveView.Socket{} = socket
      page = html(socket)
      assert page =~ "Foto belum bisa disimpan. Coba lagi."
      assert page =~ "1.000.000"
      assert page =~ "dari kas"
      assert socket.assigns.pending_proof == proof()

      Zahlungs.StubS3.work(:put)
      assert is_nil(ask(socket, "1.000.000", "dari kas").assigns.asking)
    end

    # Its upload process has ended by then, but the entry is still listed.
    test "closing after the photo was uploaded doesn't crash", ctx do
      socket = ServiceWalletLive |> mount_live(ctx.admin) |> event("open_request")
      {ended, ref} = spawn_monitor(fn -> :ok end)
      assert_receive {:DOWN, ^ref, :process, ^ended, _}

      uploaded = %{
        socket.assigns.uploads.proof
        | entries: [%Phoenix.LiveView.UploadEntry{ref: "0", done?: true, progress: 100}],
          entry_refs_to_pids: %{"0" => ended}
      }

      socket = put_in(socket.assigns.uploads.proof, uploaded)

      refute socket |> event("close_request") |> html() =~ "request-form"
    end

    test "with several accounts, the one transferred to is chosen", ctx do
      other = another_topup_account_fixture(ctx.operator)
      socket = ServiceWalletLive |> mount_live(ctx.admin) |> event("open_request")
      page = html(socket)
      assert page =~ "Bank Contoh"
      assert page =~ "Bank Lain"
      assert page =~ ~s(data-copy="9876543210")
      refute page =~ ~r/<input[^>]* checked/

      socket = socket |> with_proof() |> ask("1.000", "dari kas")
      page = html(socket)
      assert page =~ "Pilih rekening yang Anda transfer."
      assert page =~ "Foto bukti sudah dipilih."
      assert page =~ "dari kas"
      assert requests() == []

      params = %{"amount" => "1.000", "note" => "", "account_id" => "#{other.id}"}
      socket = event(socket, "change_request", %{"request" => params})
      assert html(socket) =~ ~r/<input[^>]* checked/
      refute html(socket) =~ "Pilih rekening yang Anda transfer."

      event(socket, "submit_request", %{"request" => params})
      assert [%{transfer_to: "Bank Lain 9876543210" <> _}] = requests()
    end

    test "an account that wasn't shown can't be chosen", ctx do
      another_topup_account_fixture(ctx.operator)
      socket = ServiceWalletLive |> mount_live(ctx.admin) |> event("open_request")

      late =
        another_topup_account_fixture(ctx.operator, {"Bank Baru", "55555", "Pengelola Contoh"})

      params = %{"amount" => "1.000", "note" => "", "account_id" => "#{late.id}"}
      socket = socket |> with_proof() |> event("submit_request", %{"request" => params})
      assert html(socket) =~ "Pilih rekening yang Anda transfer."
      assert requests() == []
    end

    test "with three waiting, says so before anyone transfers", ctx do
      for _ <- 1..3, do: topup_request_fixture(ctx.admin)
      socket = ServiceWalletLive |> mount_live(ctx.admin) |> event("open_request")
      assert flash(socket, :error) =~ "Masih ada 3 pengajuan yang menunggu."
      refute html(socket) =~ "request-form"
    end

    test "a third one sent from another tab loses nothing typed or picked", ctx do
      socket = ServiceWalletLive |> mount_live(ctx.admin) |> event("open_request")
      [first | _] = for _ <- 1..3, do: topup_request_fixture(ctx.admin)

      socket = socket |> with_proof() |> ask("1.000", "dari kas")
      page = html(socket)
      assert page =~ "request-form"
      assert page =~ "Masih ada 3 pengajuan yang menunggu."
      assert page =~ "dari kas"
      assert page =~ "Foto bukti sudah dipilih."
      assert length(requests()) == 3

      {:ok, _} = TopupRequests.cancel(ctx.admin, first.id)
      ask(socket, "1.000", "dari kas")
      assert length(requests()) == 4
    end

    test "the photo's error goes once something changes", ctx do
      socket = ServiceWalletLive |> mount_live(ctx.admin) |> event("open_request") |> ask("1.000")
      assert html(socket) =~ "Pilih foto bukti transfer."

      # What a newly picked photo sends.
      socket =
        event(socket, "change_request", %{"request" => %{"amount" => "1.000", "note" => ""}})

      refute html(socket) =~ "Pilih foto bukti transfer."
    end

    test "can be taken back until it is decided", ctx do
      [a, b, c] = for _ <- 1..3, do: topup_request_fixture(ctx.admin)
      socket = mount_live(ServiceWalletLive, ctx.admin)

      socket = event(socket, "cancel_request", %{"id" => a.id})
      assert flash(socket, :info) == "Pengajuan dibatalkan."
      socket = event(socket, "cancel_request", %{"id" => "#{b.id}"})
      assert html(socket) =~ "Dibatalkan"

      {:ok, _} = TopupRequests.reject(ctx.operator, c.id, "uang belum masuk")
      socket = event(socket, "cancel_request", %{"id" => c.id})
      assert flash(socket, :error) == "Pengajuan ini sudah diputuskan."
      assert html(socket) =~ "uang belum masuk"
    end

    test "a decision shows by itself, without the operator's email", ctx do
      request = topup_request_fixture(ctx.admin)
      socket = mount_live(ServiceWalletLive, ctx.admin, connected: true)

      {:ok, _} = TopupRequests.approve(ctx.operator, request.id, "450000", "yang masuk segitu")
      id = default_org().id
      assert_received {:topup_requests_changed, ^id}

      page = socket |> info({:topup_requests_changed, id}) |> html()
      assert page =~ "Rp 1.000.000"
      assert page =~ "Disetujui Rp 450.000"
      assert page =~ "yang masuk segitu"
      assert page =~ "Pengelola Zahlungs"
      refute page =~ ctx.operator.email
    end

    test "requests are paged by 25", ctx do
      for n <- 1..26 do
        request = topup_request_fixture(ctx.admin, "1000", "catatan-#{n}.")
        {:ok, _} = TopupRequests.cancel(ctx.admin, request.id)
      end

      socket = mount_live(ServiceWalletLive, ctx.admin)
      refute html(socket) =~ "catatan-1."

      for to <- [2, "2", 99],
          do: assert(socket |> event("requests_page", %{"to" => to}) |> html() =~ "catatan-1.")
    end
  end

  describe "a low balance" do
    setup do
      org = default_org()
      central!(org)
      %{operator: superadmin_fixture(), admin: admin(), org: org}
    end

    defp central!(org) do
      import Ecto.Query
      Repo.update_all(where(Organization, id: ^org.id), set: [service_source: "central"])
    end

    defp page(ctx), do: mount_live(ServiceWalletLive, ctx.admin)

    test "is told, with what to do, and follows the balance", ctx do
      top_up!(ctx.operator, ctx.org, "80000", "x")
      socket = page(ctx)
      assert html(socket) =~ "Saldo layanan menipis: Rp 80.000"
      assert html(socket) =~ "Ingatkan bila di bawah Rp 100.000"
      refute html(socket) =~ "sedang diperiksa"

      top_up!(ctx.operator, ctx.org, "20000", "x")
      socket = info(socket, {:service_wallet_changed, ctx.org.id})
      refute html(socket) =~ "menipis"
      assert html(socket) =~ "Ingatkan bila di bawah Rp 100.000"

      attrs = %{"amount" => "-105000", "note" => "uji"}
      {:ok, _} = ServiceWallets.correct(ctx.operator, ctx.org.id, attrs)
      socket = info(socket, {:service_wallet_changed, ctx.org.id})
      assert html(socket) =~ "Saldo layanan habis: -Rp 5.000"
    end

    test "says when a request is being looked at", ctx do
      topup_account_fixture(ctx.operator)
      socket = page(ctx)
      refute html(socket) =~ "Pengajuan isi saldo sedang diperiksa."
      topup_request_fixture(ctx.admin)
      socket = info(socket, {:topup_requests_changed, ctx.org.id})
      assert html(socket) =~ "Pengajuan isi saldo sedang diperiksa."
    end

    test "the limit is changed in a popup", ctx do
      top_up!(ctx.operator, ctx.org, "150000", "x")
      socket = page(ctx)
      refute html(socket) =~ "limit-dialog"

      # Nothing is open: nothing is saved.
      event(socket, "save_limit", %{"limit" => "5.000"})
      assert Decimal.equal?(ServiceWallets.warning(ctx.org.id).limit, 100_000)

      socket = event(socket, "open_limit")
      assert html(socket) =~ "limit-dialog"

      for wrong <- ["1.500.000.00", "", "-5", "2.000.000.000", %{"a" => "b"}, nil] do
        refused = event(socket, "save_limit", %{"limit" => wrong})
        assert refused.assigns.limiting.error
        assert html(refused) =~ "limit-dialog"
        assert Decimal.equal?(ServiceWallets.warning(ctx.org.id).limit, 100_000)
      end

      typed = event(socket, "save_limit", %{"limit" => "1.500.000.00"})
      assert html(typed) =~ "1.500.000.00"

      socket = event(typed, "save_limit", %{"limit" => "250.000"})
      refute html(socket) =~ "limit-dialog"
      assert html(socket) =~ "Ingatkan bila di bawah Rp 250.000"
      assert html(socket) =~ "Saldo layanan menipis: Rp 150.000"

      closed = socket |> event("open_limit") |> event("close_limit")
      refute html(closed) =~ "limit-dialog"
      socket = socket |> event("open_limit") |> event("save_limit", %{"limit" => "0"})
      assert html(socket) =~ "Ingatkan bila saldo habis"
    end

    test "says nothing to an organization on its own account", ctx do
      import Ecto.Query
      Repo.update_all(where(Organization, id: ^ctx.org.id), set: [service_source: "own"])
      page = html(page(ctx))
      refute page =~ "Saldo layanan habis"
      refute page =~ "Ingatkan bila"
    end

    test "leads an admin's home, in one store and in all", ctx do
      top_up!(ctx.operator, ctx.org, "80000", "x")

      for store <- [default_store().id, "all"] do
        page =
          build_conn()
          |> log_in_user(ctx.admin)
          |> Plug.Conn.put_session(:store_id, store)
          |> get("/home")
          |> html_response(200)

        [card] = Regex.run(~r{<section id="needs-action".*?</section>}s, page)
        assert card =~ "Saldo layanan menipis: Rp 80.000"
        assert card =~ ~s(href="/admin/service-balance")
        refute card =~ "Tidak ada yang perlu diurus."
      end

      home = build_conn() |> log_in_user(user_fixture()) |> get("/home") |> html_response(200)
      refute home =~ "Saldo layanan"
      refute home =~ "80.000"
    end

    test "is not on the home of one with enough, or on its own account", ctx do
      import Ecto.Query

      home = fn ->
        build_conn() |> log_in_user(ctx.admin) |> get("/home") |> html_response(200)
      end

      assert home.() =~ "Saldo layanan habis: Rp 0"
      top_up!(ctx.operator, ctx.org, "100000", "x")
      refute home.() =~ ~r/Saldo layanan (habis|menipis)/
      Repo.update_all(where(Organization, id: ^ctx.org.id), set: [service_source: "own"])
      attrs = %{"amount" => "-100000", "note" => "uji"}
      {:ok, _} = ServiceWallets.correct(ctx.operator, ctx.org.id, attrs)
      refute home.() =~ ~r/Saldo layanan (habis|menipis)/
    end
  end
end
