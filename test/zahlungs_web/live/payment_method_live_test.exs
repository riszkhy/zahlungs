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
end
