defmodule ZahlungsWeb.PlatformLive.TopupAccountsTest do
  # Not async: the accounts are one list for the whole platform.
  use ZahlungsWeb.ConnCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.TopupRequestsFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.TopupAccounts, as: Accounts
  alias ZahlungsWeb.PlatformLive.TopupAccounts

  @path "/platform/balances/account"
  @account %{
    "bank_name" => "Bank Contoh",
    "account_number" => "1234567890",
    "account_holder" => "Pengelola Contoh"
  }

  test "is for the platform operator only", %{conn: conn} do
    {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
    operator = superadmin_fixture()

    assert conn |> get(@path) |> redirected_to() == "/users/log_in"
    assert build_conn() |> log_in_user(admin) |> get(@path) |> redirected_to() == "/"

    assert build_conn() |> log_in_user(operator) |> get(@path) |> html_response(200) =~
             "Rekening tujuan"
  end

  describe "the list" do
    setup do
      operator = superadmin_fixture()
      topup_account_fixture(operator, nil)
      %{operator: operator, socket: mount_live(TopupAccounts, operator)}
    end

    test "a saved account goes to the list and the form is empty again", %{socket: socket} do
      assert html(socket) =~ "Pengajuan isi saldo tertutup"

      socket = event(socket, "save", %{"account" => %{@account | "account_number" => "12"}})
      assert html(socket) =~ "harus 5-20 angka"
      assert html(socket) =~ ~s(value="Pengelola Contoh")
      typed_in = socket.assigns.form_key

      socket = event(socket, "save", %{"account" => @account})
      assert flash(socket, :info) == "Rekening tujuan ditambahkan."
      page = html(socket)
      refute page =~ "Pengajuan isi saldo tertutup"
      refute page =~ ~s(value="Pengelola Contoh")
      refute page =~ "harus 5-20 angka"
      # A new form, so a field that still has the focus is emptied too.
      assert socket.assigns.form_key != typed_in
      assert page =~ "1234567890"
      assert page =~ "a.n. Pengelola Contoh"

      socket = event(socket, "save", %{"account" => @account})
      assert html(socket) =~ "sudah ada untuk bank ini"

      socket = event(socket, "save", %{"account" => %{@account | "bank_name" => "Bank Lain"}})
      assert length(Accounts.list()) == 2
      assert html(socket) =~ "Bank Lain"
    end

    test "an account is changed in the same form", %{operator: operator, socket: socket} do
      account = topup_account_fixture(operator)
      socket = event(socket, "edit", %{"id" => "#{account.id}"})
      assert html(socket) =~ "Ubah rekening"
      assert html(socket) =~ ~s(value="1234567890")

      cancelled = event(socket, "cancel_edit")
      refute html(cancelled) =~ ~s(value="1234567890")

      socket = event(socket, "save", %{"account" => %{@account | "account_number" => "55555"}})
      assert flash(socket, :info) == "Rekening tujuan diubah."
      assert html(socket) =~ "Tambah rekening"
      assert [%{account_number: "55555"}] = Accounts.list()
    end

    test "turning the last one off closes the requests", %{operator: operator, socket: socket} do
      account = topup_account_fixture(operator)
      socket = event(socket, "set_active", %{"id" => account.id, "active" => "false"})
      assert flash(socket, :info) == "Rekening dinonaktifkan."
      assert html(socket) =~ "Nonaktif"
      assert html(socket) =~ "Pengajuan isi saldo tertutup"

      socket = event(socket, "set_active", %{"id" => account.id, "active" => "true"})
      refute html(socket) =~ "Pengajuan isi saldo tertutup"
    end
  end
end
