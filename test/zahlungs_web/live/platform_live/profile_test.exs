defmodule ZahlungsWeb.PlatformLive.ProfileTest do
  # Not async: there is one account for the whole platform.
  use ZahlungsWeb.ConnCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.CentralServicesFixtures
  import Zahlungs.StoresFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Accounts, Repo}
  alias Zahlungs.CentralServices.{Account, ProviderBalance}
  alias Zahlungs.Services.Provider.Sbi.StubClient
  alias ZahlungsWeb.PlatformLive.Profile

  @path "/platform/profile"

  setup do
    clear_central_services()
    %{operator: superadmin_fixture(%{name: "Budi"})}
  end

  defp saldo(amount),
    do: {:ok, 200, %{"status" => "success", "code" => 200, "data" => %{"saldo" => amount}}}

  test "is for the platform operator only, from their menu", %{conn: conn, operator: operator} do
    cashier = user_fixture()
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")

    assert conn |> get(@path) |> redirected_to() == "/users/log_in"

    for user <- [cashier, admin],
        do: assert(build_conn() |> log_in_user(user) |> get(@path) |> redirected_to() == "/")

    page = build_conn() |> log_in_user(operator) |> get(@path) |> html_response(200)
    assert page =~ ~s(href="#{@path}")
    refute page =~ ~s(href="/users/settings")

    home = build_conn() |> log_in_user(admin) |> get("/home") |> html_response(200)
    assert home =~ ~s(href="/users/settings")
    refute home =~ @path
  end

  test "shows who is signed in", %{operator: operator} do
    page = Profile |> mount_live(operator) |> html()
    assert page =~ "Budi"
    assert page =~ operator.email
    assert page =~ "Pengelola Zahlungs"
    assert page =~ "Terdaftar sejak"
  end

  describe "the name" do
    test "is changed", %{operator: operator} do
      socket = Profile |> mount_live(operator) |> event("save_name", %{"name" => " Sari "})
      assert flash(socket, :info) == "Nama disimpan."
      assert html(socket) =~ "Sari"
      refute html(socket) =~ "Budi"
      assert Repo.reload!(operator, skip_org_id: true).name == "Sari"
    end

    test "is refused when blank or too long, keeping what was typed", %{operator: operator} do
      long = String.duplicate("a", 161)

      for {typed, error} <- [{" ", "Isi nama Anda."}, {long, "Nama paling banyak 160 huruf."}] do
        page = Profile |> mount_live(operator) |> event("save_name", %{"name" => typed}) |> html()
        assert page =~ error
        assert page =~ ~s(value="#{typed}")
      end

      Profile |> mount_live(operator) |> event("save_name", %{"name" => %{"a" => "b"}})
      assert Repo.reload!(operator, skip_org_id: true).name == "Budi"
    end

    test "typed is kept while the balance changes", %{operator: operator} do
      page =
        Profile
        |> mount_live(operator)
        |> event("type_name", %{"name" => "Sar"})
        |> info(:provider_balance_changed)
        |> html()

      assert page =~ ~s(value="Sar")
    end
  end

  describe "the balance at SBI" do
    test "is asked for only when told to", %{operator: operator} do
      central_account_fixture(operator)
      organization_fixture(service_source: "central")
      socket = mount_live(Profile, operator, connected: true)
      assert StubClient.requests() == []
      assert html(socket) =~ "Belum dicek."
      assert html(socket) =~ ~s(href="/platform/services/account")

      StubClient.expect("balance", saldo(320_000))
      page = socket |> event("check") |> html()
      assert page =~ "Rp 320.000"
      assert page =~ "Menipis"

      StubClient.expect("balance", {:error, :timeout})
      page = socket |> event("check") |> html()
      assert page =~ "Pengecekan terakhir gagal: SBI tidak menjawab."
      assert page =~ "Rp 320.000"
    end

    test "follows a check made elsewhere", %{operator: operator} do
      central_account_fixture(operator)
      socket = mount_live(Profile, operator, connected: true)
      StubClient.expect("balance", saldo(320_000))
      :ok = ProviderBalance.check(operator)
      assert_received :provider_balance_changed
      assert socket |> info(:provider_balance_changed) |> html() =~ "Rp 320.000"
    end

    test "without an account says where to fill it in", %{operator: operator} do
      socket = mount_live(Profile, operator)
      assert html(socket) =~ "Akun SBI belum diisi."
      assert html(socket) =~ ~s(href="/platform/services/account")
      refute html(socket) =~ "Cek sekarang"
      assert socket |> event("check") |> flash(:error) == "Isi akun SBI dulu."
      assert StubClient.requests() == []
    end

    test "is said once: no warning bar above the card", %{conn: conn, operator: operator} do
      central_account_fixture(operator)
      organization_fixture(service_source: "central")
      Repo.update_all(Account, set: [balance: 0, balance_checked_at: ~N[2026-12-24 07:20:00]])
      conn = log_in_user(conn, operator)

      page = conn |> get(@path) |> html_response(200)
      assert page =~ "Habis"
      refute page =~ "provider-balance-bar"
      assert conn |> get("/platform/brands") |> html_response(200) =~ "provider-balance-bar"
    end
  end
end
