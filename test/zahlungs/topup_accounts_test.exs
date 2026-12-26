defmodule Zahlungs.TopupAccountsTest do
  # Not async: the accounts are one list for the whole platform.
  use Zahlungs.DataCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.TopupRequestsFixtures

  alias Zahlungs.{Accounts, TopupAccounts}

  @account %{
    "bank_name" => " Bank Contoh ",
    "account_number" => "1234 567-890",
    "account_holder" => " Pengelola Contoh "
  }

  setup do
    operator = superadmin_fixture()
    topup_account_fixture(operator, nil)
    %{operator: operator}
  end

  test "are saved trimmed, listed by bank, and changed", %{operator: operator} do
    refute TopupAccounts.any_active?()

    {:ok, _} = TopupAccounts.create(operator, %{@account | "bank_name" => "Bank Lain"})
    {:ok, account} = TopupAccounts.create(operator, @account)
    assert TopupAccounts.label(account) == "Bank Contoh 1234567890 a.n. Pengelola Contoh"
    assert Enum.map(TopupAccounts.list(), & &1.bank_name) == ["Bank Contoh", "Bank Lain"]

    changed = %{@account | "account_number" => "9876543210"}
    assert {:ok, _} = TopupAccounts.update(operator, "#{account.id}", changed)
    assert [%{account_number: "9876543210"}, _] = TopupAccounts.list()
    assert TopupAccounts.update(operator, "abc", changed) == {:error, :not_found}
  end

  test "are turned off and on, never both ways at once", %{operator: operator} do
    {:ok, account} = TopupAccounts.create(operator, @account)
    assert TopupAccounts.any_active?()

    assert {:ok, %{active: false}} = TopupAccounts.set_active(operator, account.id, false)
    refute TopupAccounts.any_active?()
    assert TopupAccounts.list(active_only: true) == []
    assert [%{active: false}] = TopupAccounts.list()

    assert {:ok, %{active: true}} = TopupAccounts.set_active(operator, account.id, true)
    assert TopupAccounts.any_active?()
  end

  test "are complete, with a number of 5-20 digits, once per bank", %{operator: operator} do
    for {key, value} <- [
          {"bank_name", ""},
          {"account_holder", " "},
          {"account_number", ""},
          {"account_number", "1234"},
          {"account_number", "12345abc"},
          {"account_number", String.duplicate("1", 21)},
          {"bank_name", String.duplicate("a", 51)}
        ] do
      assert {:error, changeset} = TopupAccounts.create(operator, %{@account | key => value})
      assert Map.has_key?(errors_on(changeset), String.to_existing_atom(key)), "#{key}: #{value}"
    end

    {:ok, _} = TopupAccounts.create(operator, @account)
    assert {:error, changeset} = TopupAccounts.create(operator, @account)
    assert errors_on(changeset).account_number == ["sudah ada untuk bank ini"]
    assert length(TopupAccounts.list()) == 1
  end

  test "are written by the platform operator only", %{operator: operator} do
    {:ok, account} = TopupAccounts.create(operator, @account)
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")

    for user <- [admin, %{admin | role: "superadmin"}] do
      assert TopupAccounts.create(user, @account) == {:error, :not_platform_admin}
      assert TopupAccounts.update(user, account.id, @account) == {:error, :not_platform_admin}
      assert TopupAccounts.set_active(user, account.id, false) == {:error, :not_platform_admin}
    end

    assert [%{active: true}] = TopupAccounts.list()
  end
end
