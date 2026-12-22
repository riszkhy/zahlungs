defmodule ZahlungsWeb.ServiceWalletLiveTest do
  # Not async: new wallets take gap locks the sandbox holds until the test ends.
  use ZahlungsWeb.ConnCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.StoresFixtures
  import Zahlungs.TopupRequestsFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Accounts, ServiceWallets, TopupRequests}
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

  test "is for admins only, and the deposit page links to it", %{conn: conn} do
    {admin, cashier} = {admin(), user_fixture()}
    path = "/admin/service-balance"

    assert conn |> get(path) |> redirected_to() == "/users/log_in"
    assert build_conn() |> log_in_user(cashier) |> get(path) |> redirected_to() == "/"

    assert build_conn() |> log_in_user(admin) |> get(path) |> html_response(200) =~
             "Saldo layanan"

    assert build_conn() |> log_in_user(admin) |> get("/admin/deposits") |> html_response(200) =~
             ~s(href="#{path}")
  end

  test "without entries says so, and that services don't use the balance yet" do
    page = ServiceWalletLive |> mount_live(admin()) |> html()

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

    test "a fourth one waits", ctx do
      for _ <- 1..3, do: topup_request_fixture(ctx.admin)

      socket =
        ServiceWalletLive
        |> mount_live(ctx.admin)
        |> event("open_request")
        |> with_proof()
        |> ask("1.000")

      assert flash(socket, :error) == "Masih ada 3 pengajuan yang menunggu."
      assert length(requests()) == 3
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
end
