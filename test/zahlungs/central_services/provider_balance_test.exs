defmodule Zahlungs.CentralServices.ProviderBalanceTest do
  # Not async: there is one account for the whole platform.
  use Zahlungs.DataCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.CentralServicesFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{Accounts, ServiceWallets}
  alias Zahlungs.CentralServices.{Account, ProviderBalance}

  setup do
    clear_central_services()
    %{operator: superadmin_fixture()}
  end

  defp not_operators do
    cashier = user_fixture()
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    [cashier, admin, %{admin | role: "superadmin"}]
  end

  defp status(operator) do
    {:ok, status} = ProviderBalance.status(operator)
    status
  end

  defp central(attrs \\ %{}),
    do: attrs |> Map.new() |> Map.put(:service_source, "central") |> organization_fixture()

  defp equal?(decimal, number), do: Decimal.equal?(decimal, number)

  test "the rule, in its order" do
    now = ~N[2026-12-24 07:00:00]
    account = fn attrs -> struct(%Account{low_balance_limit: Decimal.new(500_000)}, attrs) end
    level = fn attrs -> ProviderBalance.level(account.(attrs), true, now) end
    d = &Decimal.new/1

    assert level.(%{}) == nil
    assert level.(%{balance: d.(500_000)}) == nil
    assert level.(%{balance: d.(499_999)}) == :low
    assert level.(%{balance: d.(0)}) == :empty
    assert level.(%{balance: d.(-1)}) == :empty
    assert level.(%{balance: d.(1), low_balance_limit: d.(0)}) == nil

    assert level.(%{balance: d.(900_000), balance_failing_since: ~N[2026-12-24 06:00:01]}) == nil

    assert level.(%{balance: d.(0), balance_failing_since: ~N[2026-12-24 06:00:00]}) ==
             :unreachable

    assert level.(%{balance_failing_since: ~N[2026-12-24 06:00:00]}) == :unreachable
    assert ProviderBalance.level(account.(%{balance: d.(0)}), false, now) == nil
    assert ProviderBalance.level(nil, true, now) == nil
  end

  test "a new account has the default limit and no balance yet", %{operator: operator} do
    assert status(operator) == nil
    central_account_fixture(operator)

    assert %{level: nil, balance: nil, checked_at: nil, failing_since: nil, error: nil} =
             status = status(operator)

    assert equal?(status.limit, 500_000)
  end

  test "has a level only while an active organization sells", %{operator: operator} do
    central_account_fixture(operator)
    Repo.update_all(Account, set: [balance: 1])

    central(status: "suspended")
    organization_fixture()
    assert status(operator).level == nil

    central()
    assert status(operator).level == :low
  end

  test "the limit is whole rupiah from 0 to a billion", %{operator: operator} do
    assert ProviderBalance.set_limit(operator, "750000") == {:error, :no_account}

    central_account_fixture(operator)
    ProviderBalance.subscribe()

    for amount <- ["0", "1000000000", Decimal.new(750_000)] do
      assert {:ok, %Account{}} = ProviderBalance.set_limit(operator, amount)
      assert_received :provider_balance_changed
      assert equal?(status(operator).limit, Decimal.new(amount))
    end

    for amount <- ["-1", "1000.5", "1000000001", "", nil, "abc"] do
      assert {:error, %Ecto.Changeset{errors: [low_balance_limit: _]}} =
               ProviderBalance.set_limit(operator, amount)
    end

    assert equal?(status(operator).limit, 750_000)
    refute_received :provider_balance_changed
  end

  test "is the platform operator's only", %{operator: operator} do
    central_account_fixture(operator)

    for user <- not_operators() do
      assert ProviderBalance.status(user) == {:error, :not_platform_admin}
      assert ProviderBalance.set_limit(user, "1") == {:error, :not_platform_admin}
      assert ServiceWallets.spendable(user) == {:error, :not_platform_admin}
    end

    assert equal?(status(operator).limit, 500_000)
  end

  test "the balances organizations can still spend", %{operator: operator} do
    {:ok, before} = ServiceWallets.spendable(operator)

    for {org, amount} <- [
          {central(), 300_000},
          {central(), -5_000},
          {organization_fixture(), 900_000},
          {central(status: "suspended"), 700_000}
        ],
        do:
          Repo.insert!(%ServiceWallets.Wallet{
            organization_id: org.id,
            balance: Decimal.new(amount)
          })

    {:ok, total} = ServiceWallets.spendable(operator)
    assert equal?(Decimal.sub(total, before), 300_000)
  end
end
