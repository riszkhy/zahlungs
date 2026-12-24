defmodule Zahlungs.Services.BalanceCheckerTest do
  # Not async: there is one account for the whole platform.
  use Zahlungs.DataCase, async: false

  import ExUnit.CaptureLog
  import Zahlungs.AccountsFixtures
  import Zahlungs.CentralServicesFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.CentralServices.ProviderBalance
  alias Zahlungs.Services.BalanceChecker
  alias Zahlungs.Services.Provider.Sbi.StubClient

  setup do
    clear_central_services()
    %{operator: superadmin_fixture()}
  end

  test "a round checks the balance", %{operator: operator} do
    central_account_fixture(operator)
    organization_fixture(service_source: "central")
    StubClient.expect("balance", {:ok, 200, %{"data" => %{"saldo" => 320_000}}})

    assert BalanceChecker.handle_info(:tick, nil) == {:noreply, nil}
    assert {:ok, %{level: :low}} = ProviderBalance.status(operator)
  end

  test "a round that fails for good is logged and doesn't end the checker" do
    log =
      capture_log(fn ->
        assert BalanceChecker.round(fn -> raise "database gone" end) == :error
      end)

    assert log =~ "database gone"
  end
end
