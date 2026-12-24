defmodule ZahlungsWeb.ProviderBalanceBarTest do
  # Not async: there is one account for the whole platform.
  use ZahlungsWeb.ConnCase, async: false

  import Phoenix.LiveViewTest, only: [render_component: 2]
  import Zahlungs.AccountsFixtures
  import Zahlungs.CentralServicesFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{Accounts, LocalTime, Repo}
  alias Zahlungs.CentralServices.Account
  alias ZahlungsWeb.ProviderBalanceBar

  # 14:20 in the default zone.
  @now ~N[2026-12-24 07:20:00]

  defp bar(attrs) do
    status =
      Map.merge(
        %{
          level: :low,
          balance: Decimal.new(320_000),
          checked_at: @now,
          failing_since: nil,
          today: ~D[2026-12-24]
        },
        Map.new(attrs)
      )

    html = render_component(&ProviderBalanceBar.bar/1, status: status)
    assert html =~ ~s(href="/platform/services/account")
    assert html =~ "Lihat"

    html
    |> String.replace(~r/<[^>]+>/, " ")
    |> String.replace(~r/\s+/, " ")
  end

  describe "the bar" do
    test "says how much is left and when that was" do
      assert bar(level: :low) =~ "Saldo SBI menipis: Rp 320.000 · dicek 14:20"
      assert bar(level: :empty, balance: Decimal.new(0)) =~ "Saldo SBI habis: Rp 0 · dicek 14:20"
    end

    test "says since when the balance can't be checked" do
      failing = [level: :unreachable, failing_since: ~N[2026-12-24 06:20:00]]

      assert bar([checked_at: ~N[2026-12-24 06:10:00]] ++ failing) =~
               "Saldo SBI tidak bisa dicek sejak 13:20 · terakhir Rp 320.000, dicek 13:10"

      never = bar([balance: nil, checked_at: nil] ++ failing)
      assert never =~ "Saldo SBI tidak bisa dicek sejak 13:20"
      refute never =~ "terakhir"
    end

    test "names the day when it wasn't today, by the local clock" do
      assert bar(checked_at: ~N[2026-12-23 07:20:00]) =~ "dicek 23 Dec 2026 14:20"
      # 23:30 the evening before, and half past midnight today.
      assert bar(checked_at: ~N[2026-12-23 16:30:00]) =~ "dicek 23 Dec 2026 23:30"
      assert bar(checked_at: ~N[2026-12-23 17:30:00]) =~ "dicek 00:30"
    end
  end

  describe "on the pages" do
    setup do
      clear_central_services()
      operator = superadmin_fixture()
      central_account_fixture(operator)
      organization_fixture(service_source: "central")
      balance(320_000)
      %{operator: operator}
    end

    defp balance(amount),
      do: Repo.update_all(Account, set: [balance: amount, balance_checked_at: @now])

    defp page(user, path),
      do: build_conn() |> log_in_user(user) |> get(path) |> html_response(200)

    test "of the platform it is everywhere but on Akun SBI", %{operator: operator} do
      for path <- ~w(/platform/organizations /platform/monitoring /platform/services),
          do: assert(page(operator, path) =~ "Saldo SBI menipis")

      refute page(operator, "/platform/services/account") =~ "Saldo SBI menipis"

      balance(500_000)
      refute page(operator, "/platform/organizations") =~ "Saldo SBI menipis"
    end

    test "of an organization it never is" do
      {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
      refute page(admin, "/home") =~ "Saldo SBI"
      refute page(admin, "/admin/service-balance") =~ "Saldo SBI"
    end

    test "it follows a change, and leaves the page its own messages", %{operator: operator} do
      socket = %Phoenix.LiveView.Socket{
        assigns: %{__changed__: %{}, current_user: operator, provider_warning: nil}
      }

      assert {:halt, socket} = ProviderBalanceBar.changed(:provider_balance_changed, socket)
      assert %{level: :low, today: today} = socket.assigns.provider_warning
      assert today == LocalTime.today()

      balance(900_000)
      assert {:halt, socket} = ProviderBalanceBar.changed(:provider_balance_changed, socket)
      assert socket.assigns.provider_warning == nil

      assert ProviderBalanceBar.changed({:organizations_changed, 1}, socket) == {:cont, socket}
    end
  end
end
