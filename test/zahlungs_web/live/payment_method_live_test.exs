defmodule ZahlungsWeb.PaymentMethodLiveTest do
  @moduledoc """
  The admin's payment methods (`/admin/payment-methods`): access via `get/2`,
  saving by driving the LiveView's callbacks.
  """
  use ZahlungsWeb.ConnCase, async: true

  import Zahlungs.AccountsFixtures
  import Zahlungs.StoresFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Accounts, Organizations}
  alias ZahlungsWeb.PaymentMethodLive

  defp admin_fixture do
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    admin
  end

  # The method's checkbox tag.
  defp box(html, method) do
    Regex.scan(~r/<input[^>]*type="checkbox"[^>]*>/, html)
    |> List.flatten()
    |> Enum.find(&(&1 =~ ~s(value="#{method}")))
  end

  defp checked?(html, method), do: box(html, method) =~ ~r/\schecked/

  test "is for admins only, and in their menu", %{conn: conn} do
    assert conn |> get("/admin/payment-methods") |> redirected_to() == "/users/log_in"

    assert build_conn()
           |> log_in_user(user_fixture())
           |> get("/admin/payment-methods")
           |> redirected_to() == "/"

    html =
      build_conn()
      |> log_in_user(admin_fixture())
      |> get("/admin/payment-methods")
      |> html_response(200)

    assert html =~ ~s(href="/admin/payment-methods")
    assert html =~ "Berlaku di semua cabang: Kasir, Layanan, dan pelunasan piutang."
  end

  test "shows what is on; Tunai can't be turned off" do
    take_only(["qris"])
    html = PaymentMethodLive |> mount_live(admin_fixture()) |> html()

    assert checked?(html, "cash")
    assert box(html, "cash") =~ ~r/\sdisabled/
    assert checked?(html, "qris")
    refute box(html, "qris") =~ ~r/\sdisabled/
    for method <- ~w(card transfer credit), do: refute(checked?(html, method))
  end

  test "saves the ticked methods, also when none is" do
    admin = admin_fixture()

    socket =
      PaymentMethodLive |> mount_live(admin) |> event("save", %{"methods" => ["qris", "credit"]})

    assert flash(socket, :info) == "Metode pembayaran disimpan."
    assert Organizations.payment_methods(admin.organization_id) == ["cash", "qris", "credit"]
    assert checked?(html(socket), "credit")
    refute checked?(html(socket), "card")

    # An untouched form with every box empty sends no "methods" at all.
    event(socket, "save", %{})
    assert Organizations.payment_methods(admin.organization_id) == ["cash"]
  end

  test "someone no longer an admin can't save" do
    admin = admin_fixture()
    socket = mount_live(PaymentMethodLive, admin)
    {:ok, _} = Accounts.set_user_role(admin, "cashier")

    assert socket |> event("save", %{}) |> flash(:error)
    assert "qris" in Organizations.payment_methods(admin.organization_id)
  end

  describe "transfer accounts" do
    alias Zahlungs.TransferAccounts

    @account %{
      "bank_name" => "Bank Contoh",
      "account_number" => "1234567890",
      "account_holder" => "Toko Contoh"
    }

    test "lists the accounts under Transfer" do
      admin = admin_fixture()
      transfer_account_fixture(%{account_number: "1234567890"})
      off = transfer_account_fixture(%{bank_name: "Bank Lain", account_number: "9876543210"})
      {:ok, _} = TransferAccounts.set_active(admin, off, false)

      html = PaymentMethodLive |> mount_live(admin) |> html()

      assert html =~ "Rekening tujuan transfer"
      assert html =~ "Bank Contoh"
      assert html =~ "1234567890"
      assert html =~ "Toko Contoh"
      assert html =~ ~r/Bank Lain.*Nonaktif/s
    end

    test "adds an account" do
      socket =
        PaymentMethodLive
        |> mount_live(admin_fixture())
        |> event("new_account")
        |> event("save_account", %{"account" => @account})

      assert flash(socket, :info) == "Rekening disimpan."
      refute socket.assigns.account_form
      assert html(socket) =~ "1234567890"
      assert [%{bank_name: "Bank Contoh"}] = TransferAccounts.list()
    end

    test "a bad number shows the field's error and keeps the dialog open" do
      socket =
        PaymentMethodLive
        |> mount_live(admin_fixture())
        |> event("new_account")
        |> event("save_account", %{"account" => %{@account | "account_number" => "12ab"}})

      assert socket.assigns.account_form
      assert html(socket) =~ "harus 5-20 angka"
      assert TransferAccounts.list() == []
    end

    test "edits and deactivates an account" do
      account = transfer_account_fixture(%{account_number: "1234567890"})
      socket = mount_live(PaymentMethodLive, admin_fixture())

      socket =
        socket
        |> event("edit_account", %{"id" => account.id})
        |> event("save_account", %{"account" => %{@account | "bank_name" => "Bank Lain"}})

      assert flash(socket, :info) == "Rekening disimpan."
      assert TransferAccounts.get!(account.id).bank_name == "Bank Lain"

      socket = event(socket, "toggle_account", %{"id" => "#{account.id}"})
      refute TransferAccounts.get!(account.id).active
      assert html(socket) =~ "Nonaktif"

      event(socket, "toggle_account", %{"id" => account.id})
      assert TransferAccounts.get!(account.id).active
    end

    test "warns when Transfer is ticked without an active account; saving keeps it ticked" do
      admin = admin_fixture()
      take_only(["transfer"])
      warning = "Transfer belum tampil di kasir: tambahkan rekening aktif."

      socket = mount_live(PaymentMethodLive, admin)
      assert html(socket) =~ warning
      assert checked?(html(socket), "transfer")

      socket = event(socket, "save", %{"methods" => ["transfer"]})
      assert checked?(html(socket), "transfer")

      transfer_account_fixture()
      refute PaymentMethodLive |> mount_live(admin) |> html() =~ warning
    end

    test "a cashier's stale page can't change accounts" do
      admin = admin_fixture()
      socket = mount_live(PaymentMethodLive, admin)
      {:ok, _} = Accounts.set_user_role(admin, "cashier")

      socket = socket |> event("new_account") |> event("save_account", %{"account" => @account})
      assert flash(socket, :error) == "Hanya admin yang bisa mengubah rekening."
      assert TransferAccounts.list() == []
    end
  end
end
