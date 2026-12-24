defmodule Zahlungs.CentralServices.ProviderBalanceTest do
  # Not async: there is one account for the whole platform.
  use Zahlungs.DataCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.CentralServicesFixtures
  import Zahlungs.StoresFixtures

  import ExUnit.CaptureLog

  alias Zahlungs.{Accounts, CentralServices, Organizations, ServiceWallets}
  alias Zahlungs.CentralServices.{Account, ProviderBalance}
  alias Zahlungs.Services.Provider.Sbi.StubClient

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

  defp saldo(amount),
    do: {:ok, 200, %{"status" => "success", "code" => 200, "data" => %{"saldo" => amount}}}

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

  describe "a check" do
    test "stores the balance and its time", %{operator: operator} do
      assert ProviderBalance.check(operator) == {:error, :no_account}

      central_account_fixture(operator)
      ProviderBalance.subscribe()
      StubClient.expect("balance", saldo(320_000))
      assert ProviderBalance.check(operator) == :ok
      assert_received :provider_balance_changed

      assert %{failing_since: nil, error: nil, checked_at: %NaiveDateTime{} = at} =
               status = status(operator)

      assert equal?(status.balance, 320_000)
      assert abs(NaiveDateTime.diff(NaiveDateTime.utc_now(), at)) < 60
    end

    test "that fails keeps the last balance and the time it began", %{operator: operator} do
      central()
      central_account_fixture(operator)
      StubClient.expect("balance", saldo(900_000))
      ProviderBalance.check(operator)
      %{checked_at: checked_at} = status(operator)

      StubClient.expect("balance", {:error, :timeout})
      assert ProviderBalance.check(operator) == :ok

      assert %{level: nil, checked_at: ^checked_at, error: "SBI tidak menjawab."} =
               status = status(operator)

      assert %NaiveDateTime{} = status.failing_since
      assert equal?(status.balance, 900_000)

      since =
        NaiveDateTime.utc_now() |> NaiveDateTime.add(-7200) |> NaiveDateTime.truncate(:second)

      Repo.update_all(Account, set: [balance_failing_since: since])
      StubClient.expect("balance", {:error, :timeout})
      ProviderBalance.check(operator)
      assert %{level: :unreachable, failing_since: ^since} = status(operator)

      StubClient.expect("balance", saldo(800_000))
      ProviderBalance.check(operator)
      assert %{level: nil, failing_since: nil, error: nil} = status(operator)
    end

    test "with credentials that can't be read has failed", %{operator: operator} do
      central_account_fixture(operator)
      Repo.update_all(Account, set: [credentials: "rusak"])

      assert ProviderBalance.check(operator) == :ok

      assert status(operator).error ==
               "Kredensial tidak bisa dibaca. Isi ulang kredensialnya."

      assert StubClient.requests() == []

      # And the account can be filled in again.
      central_account_fixture(operator)
      StubClient.expect("balance", saldo(320_000))
      ProviderBalance.check(operator)
      assert %{error: nil, checked_at: %NaiveDateTime{}} = status(operator)
    end

    test "whose answer the code can't take has failed", %{operator: operator} do
      central_account_fixture(operator)
      StubClient.respond("balance", fn _body -> raise "4711" end)

      log = capture_log(fn -> assert ProviderBalance.check(operator) == :ok end)

      assert log =~ "RuntimeError"
      refute log =~ "4711"
      assert %{error: "Jawaban penyedia tidak dikenal.", failing_since: %{}} = status(operator)
    end

    test "of an account replaced meanwhile is dropped", %{operator: operator} do
      central_account_fixture(operator)

      StubClient.respond("balance", fn _body ->
        {:ok, _} =
          CentralServices.save_account(operator, %{
            "provider" => "sbi",
            "credentials" => %{"member_id" => "M2"}
          })

        saldo(1)
      end)

      assert ProviderBalance.check(operator) == :ok
      assert %{balance: nil, checked_at: nil, error: nil} = status(operator)
    end

    test "by itself is made only while somebody sells", %{operator: operator} do
      assert ProviderBalance.check_in_background() == :skipped

      central_account_fixture(operator)
      organization_fixture()
      central(status: "suspended")
      assert ProviderBalance.check_in_background() == :skipped
      assert StubClient.requests() == []

      central()
      StubClient.expect("balance", saldo(320_000))
      assert ProviderBalance.check_in_background() == :ok
      assert [_one] = StubClient.requests()
      assert %{level: :low} = status(operator)
    end
  end

  test "saving the account forgets the balance, not the limit", %{operator: operator} do
    central_account_fixture(operator)
    ProviderBalance.set_limit(operator, "750000")
    StubClient.expect("balance", saldo(320_000))
    ProviderBalance.check(operator)
    StubClient.expect("balance", {:error, :timeout})
    ProviderBalance.check(operator)

    ProviderBalance.subscribe()
    central_account_fixture(operator)
    assert_received :provider_balance_changed

    assert %{balance: nil, checked_at: nil, failing_since: nil, error: nil} =
             status = status(operator)

    assert equal?(status.limit, 750_000)
  end

  test "failures from before anybody sold don't count", %{operator: operator} do
    central_account_fixture(operator)
    StubClient.expect("balance", {:error, :timeout})
    ProviderBalance.check(operator)
    Repo.update_all(Account, set: [balance_failing_since: ~N[2026-12-01 03:00:00]])

    assert ProviderBalance.check_in_background() == :skipped
    central()

    assert %{level: nil, failing_since: nil, error: "SBI tidak menjawab."} = status(operator)
  end

  test "suspending or activating an organization tells the open pages", %{operator: operator} do
    org = central()
    ProviderBalance.subscribe()

    {:ok, org} = Organizations.set_status(org, "suspended", operator)
    assert_received :provider_balance_changed

    {:ok, org} = Organizations.set_status(org, "active", operator)
    assert_received :provider_balance_changed

    assert Organizations.set_status(org, "rejected", operator) == {:error, :invalid_transition}
    refute_received :provider_balance_changed
  end

  test "switching an organization tells the open pages", %{operator: operator} do
    central_account_fixture(operator)
    org = organization_fixture()
    ProviderBalance.subscribe()

    {:ok, _} = CentralServices.set_source(operator, org.id, "central")
    assert_received :provider_balance_changed

    {:ok, _} = CentralServices.set_source(operator, org.id, "central")
    refute_received :provider_balance_changed
  end
end
