defmodule Zahlungs.PlatformSettingsTest do
  # Not async: there is one row for the whole platform.
  use Zahlungs.DataCase, async: false

  import Zahlungs.AccountsFixtures

  alias Zahlungs.{Accounts, PlatformSettings}

  @account %{
    "bank_name" => " Bank Contoh ",
    "account_number" => "1234 567-890",
    "account_holder" => " Pengelola Contoh "
  }
  @blank %{"bank_name" => "", "account_number" => " ", "account_holder" => ""}

  # The database may already have the operator's own account.
  setup do
    operator = superadmin_fixture()
    {:ok, nil} = PlatformSettings.set_topup_account(operator, @blank)
    %{operator: operator}
  end

  test "is saved trimmed, changed, and cleared", %{operator: operator} do
    assert PlatformSettings.topup_account() == nil
    assert PlatformSettings.topup_account() == nil

    saved = %{
      bank_name: "Bank Contoh",
      account_number: "1234567890",
      account_holder: "Pengelola Contoh"
    }

    assert PlatformSettings.set_topup_account(operator, @account) == {:ok, saved}
    assert PlatformSettings.topup_account() == saved

    assert PlatformSettings.account_label(PlatformSettings.topup_account()) ==
             "Bank Contoh 1234567890 a.n. Pengelola Contoh"

    changed = %{@account | "bank_name" => "Bank Lain"}

    assert {:ok, %{bank_name: "Bank Lain"}} =
             PlatformSettings.set_topup_account(operator, changed)

    assert PlatformSettings.set_topup_account(operator, @blank) == {:ok, nil}
    assert PlatformSettings.topup_account() == nil
  end

  test "is all or nothing, with a number of 5-20 digits", %{operator: operator} do
    for {key, value} <- [
          {"bank_name", ""},
          {"account_holder", " "},
          {"account_number", ""},
          {"account_number", "1234"},
          {"account_number", "12345abc"},
          {"account_number", String.duplicate("1", 21)},
          {"bank_name", String.duplicate("a", 51)}
        ] do
      assert {:error, changeset} =
               PlatformSettings.set_topup_account(operator, %{@account | key => value})

      assert Map.has_key?(errors_on(changeset), String.to_existing_atom(key)), "#{key}: #{value}"
    end

    assert PlatformSettings.topup_account() == nil
  end

  test "is set by the platform operator only" do
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")

    for user <- [admin, %{admin | role: "superadmin"}] do
      assert PlatformSettings.set_topup_account(user, @account) == {:error, :not_platform_admin}
    end

    assert PlatformSettings.topup_account() == nil
  end
end
