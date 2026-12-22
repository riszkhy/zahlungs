defmodule ZahlungsWeb.PlatformLive.TopupAccountTest do
  # Not async: there is one account for the whole platform.
  use ZahlungsWeb.ConnCase, async: false

  import Zahlungs.AccountsFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Accounts, PlatformSettings}
  alias ZahlungsWeb.PlatformLive.TopupAccount

  @path "/platform/balances/account"
  @account %{
    "bank_name" => "Bank Contoh",
    "account_number" => "1234567890",
    "account_holder" => "Pengelola Contoh"
  }
  @blank %{"bank_name" => "", "account_number" => "", "account_holder" => ""}

  test "is for the platform operator only", %{conn: conn} do
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    operator = superadmin_fixture()

    assert conn |> get(@path) |> redirected_to() == "/users/log_in"
    assert build_conn() |> log_in_user(admin) |> get(@path) |> redirected_to() == "/"

    assert build_conn() |> log_in_user(operator) |> get(@path) |> html_response(200) =~
             "Rekening tujuan"
  end

  test "saves the account, shows what is wrong, and clears it" do
    operator = superadmin_fixture()
    {:ok, nil} = PlatformSettings.set_topup_account(operator, @blank)
    socket = mount_live(TopupAccount, operator)
    assert html(socket) =~ "Pengajuan isi saldo tertutup"

    socket = event(socket, "save", %{"account" => %{@account | "account_number" => "12"}})
    assert html(socket) =~ "harus 5-20 angka"
    assert html(socket) =~ "Pengelola Contoh"

    socket = event(socket, "save", %{"account" => @account})
    assert flash(socket, :info) == "Rekening tujuan disimpan."
    refute html(socket) =~ "Pengajuan isi saldo tertutup"
    assert PlatformSettings.topup_account().account_number == "1234567890"

    socket = event(socket, "save", %{"account" => @blank})
    assert flash(socket, :info) == "Rekening tujuan dikosongkan. Pengajuan isi saldo tertutup."
    assert PlatformSettings.topup_account() == nil
  end
end
