defmodule ZahlungsWeb.ServiceWalletLiveTest do
  # Not async: new wallets take gap locks the sandbox holds until the test ends.
  use ZahlungsWeb.ConnCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.StoresFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Accounts, ServiceWallets}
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
end
