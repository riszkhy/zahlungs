defmodule ZahlungsWeb.PlatformLive.CentralAccountTest do
  # Not async: there is one account for the whole platform.
  use ZahlungsWeb.ConnCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.CentralServicesFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Accounts, CentralServices}
  alias Zahlungs.Services.Provider.Sbi.StubClient
  alias ZahlungsWeb.PlatformLive.CentralAccount

  @path "/platform/services/account"

  setup do
    clear_central_services()
    %{operator: superadmin_fixture()}
  end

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
    socket = mount_live(CentralAccount, operator, connected: true)
    assert StubClient.requests() == []

    StubClient.expect(
      "balance",
      {:ok, 200, %{"status" => "success", "code" => 200, "data" => %{"saldo" => 2_450_000}}}
    )

    assert socket |> event("check") |> html() =~ "Terhubung. Saldo SBI Rp 2.450.000."

    StubClient.expect("balance", {:error, :timeout})
    assert socket |> event("check") |> html() =~ "SBI tidak menjawab."
  end

  test "credentials stay out of the logs" do
    params = %{"account" => %{"credentials" => credentials()}}
    refute inspect(Phoenix.Logger.filter_values(params)) =~ "4711"
  end
end
