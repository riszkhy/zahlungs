defmodule ZahlungsWeb.PlatformLive.CentralAccountTest do
  # Not async: there is one account for the whole platform.
  use ZahlungsWeb.ConnCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.CentralServicesFixtures
  import Zahlungs.StoresFixtures
  import ZahlungsWeb.CoreComponents, only: [format_price: 1]
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Accounts, CentralServices, Repo, ServiceWallets}
  alias Zahlungs.CentralServices.ProviderBalance
  alias Zahlungs.Services.Provider.Sbi.StubClient
  alias ZahlungsWeb.PlatformLive.CentralAccount

  @path "/platform/services/account"

  setup do
    clear_central_services()
    %{operator: superadmin_fixture()}
  end

  defp saldo(amount),
    do: {:ok, 200, %{"status" => "success", "code" => 200, "data" => %{"saldo" => amount}}}

  test "is for the platform operator only", %{conn: conn, operator: operator} do
    cashier = user_fixture()
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")

    assert conn |> get(@path) |> redirected_to() == "/users/log_in"

    for user <- [cashier, admin],
        do: assert(build_conn() |> log_in_user(user) |> get(@path) |> redirected_to() == "/")

    assert build_conn() |> log_in_user(operator) |> get(@path) |> html_response(200) =~
             "Akun SBI"
  end

  test "saves without ever showing a secret again", %{operator: operator} do
    socket = mount_live(CentralAccount, operator)

    params = %{"provider" => "sbi", "credentials" => %{"member_id" => "M1"}}
    socket = event(socket, "save", %{"account" => params})
    assert html(socket) =~ "lengkapi kredensial penyedia"
    assert html(socket) =~ ~s(value="M1")

    params = %{"provider" => "sbi", "credentials" => credentials()}
    socket = event(socket, "save", %{"account" => params})
    assert flash(socket, :info) == "Akun SBI disimpan."

    for page <- [html(socket), CentralAccount |> mount_live(operator) |> html()] do
      assert page =~ ~s(value="M1")
      assert page =~ "tersimpan"
      refute page =~ "4711"
      refute page =~ "rahasia-uji"
    end

    assert {:ok, %{provider: "sbi"}} = CentralServices.get_account(operator)
  end

  test "choosing another provider shows its own fields", %{operator: operator} do
    central_account_fixture(operator)
    socket = mount_live(CentralAccount, operator)

    params = %{"provider" => "fake", "credentials" => %{"member_id" => "M1"}}
    page = socket |> event("change", %{"account" => params}) |> html()
    assert page =~ "Secret callback"
    refute page =~ "Member ID"
    refute page =~ "tersimpan"
  end

  test "asks SBI only when told to", %{operator: operator} do
    central_account_fixture(operator)
    organization_fixture(service_source: "central")
    socket = mount_live(CentralAccount, operator, connected: true)
    assert StubClient.requests() == []
    assert html(socket) =~ "Belum dicek."

    StubClient.expect("balance", saldo(320_000))
    page = socket |> event("check") |> html()
    assert page =~ "Rp 320.000"
    assert page =~ "Menipis"
    assert page =~ ~r/Dicek \d\d \w{3} \d{4} \d\d:\d\d/
    refute page =~ "gagal"

    StubClient.expect("balance", {:error, :timeout})
    page = socket |> event("check") |> html()
    assert page =~ "Pengecekan terakhir gagal: SBI tidak menjawab."
    assert page =~ "Periksa kredensial dan alamat IP server di SBI."
    assert page =~ "Rp 320.000"
  end

  test "without an account there is nothing to check", %{operator: operator} do
    socket = mount_live(CentralAccount, operator)
    refute html(socket) =~ "Cek sekarang"
    assert socket |> event("check") |> flash(:error) == "Isi akun SBI dulu."
    assert StubClient.requests() == []
  end

  test "the limit is changed in a popup", %{operator: operator} do
    central_account_fixture(operator)
    socket = mount_live(CentralAccount, operator)
    assert html(socket) =~ "Ingatkan bila di bawah Rp 500.000"
    refute html(socket) =~ "limit-dialog"

    socket = event(socket, "open_limit")
    assert html(socket) =~ ~s(value="500.000")

    refused = event(socket, "save_limit", %{"limit" => "750.000,50"})
    assert html(refused) =~ ~s(value="750.000,50")
    assert refused.assigns.limiting.error

    socket = event(socket, "save_limit", %{"limit" => "750.000"})
    assert html(socket) =~ "Ingatkan bila di bawah Rp 750.000"
    refute html(socket) =~ "limit-dialog"

    # The popup is closed: a second click does nothing.
    socket = event(socket, "save_limit", %{"limit" => "1"})
    assert html(socket) =~ "Rp 750.000"
  end

  test "compares with what organizations can still spend", %{operator: operator} do
    central_account_fixture(operator)
    {:ok, before} = ServiceWallets.spendable(operator)
    org = organization_fixture(service_source: "central")
    Repo.insert!(%ServiceWallets.Wallet{organization_id: org.id, balance: Decimal.new(300_000)})

    page = CentralAccount |> mount_live(operator) |> html()
    assert page =~ "Saldo usaha yang bisa terpakai"
    assert page =~ format_price(Decimal.add(before, 300_000))
  end

  test "follows a check made elsewhere, keeping what is typed", %{operator: operator} do
    central_account_fixture(operator)
    socket = mount_live(CentralAccount, operator, connected: true)
    params = %{"provider" => "sbi", "credentials" => %{"member_id" => "M7"}}
    socket = event(socket, "change", %{"account" => params})

    StubClient.expect("balance", saldo(320_000))
    :ok = ProviderBalance.check(operator)
    assert_received :provider_balance_changed

    page = socket |> info(:provider_balance_changed) |> html()
    assert page =~ "Rp 320.000"
    assert page =~ ~s(value="M7")
  end

  test "credentials stay out of the logs" do
    params = %{"account" => %{"credentials" => credentials()}}
    refute inspect(Phoenix.Logger.filter_values(params)) =~ "4711"
  end
end
