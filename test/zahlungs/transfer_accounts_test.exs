defmodule Zahlungs.TransferAccountsTest do
  use Zahlungs.DataCase, async: true

  import Zahlungs.AccountsFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.TransferAccounts

  @attrs %{
    "bank_name" => "Bank Contoh",
    "account_number" => "1234567890",
    "account_holder" => "Toko Contoh"
  }

  defp admin do
    default_org()
    {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
    admin
  end

  test "an admin adds an account; the number keeps digits only" do
    {:ok, account} =
      TransferAccounts.create(admin(), %{@attrs | "account_number" => "123-456 7890"})

    assert account.account_number == "1234567890"
    assert account.active
    assert account.bank_name == "Bank Contoh"
  end

  test "a number with letters or of the wrong length is refused" do
    admin = admin()

    for number <- ["12ab34", "1234", String.duplicate("1", 21)] do
      assert {:error, %Ecto.Changeset{} = changeset} =
               TransferAccounts.create(admin, %{@attrs | "account_number" => number})

      assert errors_on(changeset)[:account_number]
    end
  end

  test "the same bank and number twice in one organization is refused" do
    admin = admin()
    {:ok, _} = TransferAccounts.create(admin, @attrs)
    assert {:error, %Ecto.Changeset{} = changeset} = TransferAccounts.create(admin, @attrs)
    assert errors_on(changeset)[:account_number]

    other = organization_fixture()

    in_org(other, fn ->
      {:ok, other_admin} =
        Zahlungs.Accounts.set_user_role(user_fixture(store_id: store_fixture().id), "admin")

      assert {:ok, _} = TransferAccounts.create(other_admin, @attrs)
    end)
  end

  test "a cashier can't add, change or deactivate" do
    account = transfer_account_fixture()
    cashier = user_fixture()

    assert TransferAccounts.create(cashier, @attrs) == {:error, :not_admin}

    assert TransferAccounts.update(cashier, account, %{"bank_name" => "Bank Lain"}) ==
             {:error, :not_admin}

    assert TransferAccounts.set_active(cashier, account, false) == {:error, :not_admin}
  end

  test "label reads bank, number and holder" do
    account = transfer_account_fixture(%{account_number: "1234567890"})
    assert TransferAccounts.label(account) == "Bank Contoh 1234567890 a.n. Toko Contoh"
  end

  test "list hides another organization's accounts; active_only drops inactive" do
    mine = transfer_account_fixture()
    off = transfer_account_fixture()
    {:ok, _} = TransferAccounts.set_active(admin(), off, false)

    other = organization_fixture()

    in_org(other, fn ->
      {:ok, other_admin} =
        Zahlungs.Accounts.set_user_role(user_fixture(store_id: store_fixture().id), "admin")

      {:ok, _} = TransferAccounts.create(other_admin, @attrs)
    end)

    ids = Enum.map(TransferAccounts.list(), & &1.id)
    assert Enum.sort(ids) == Enum.sort([mine.id, off.id])
    assert Enum.map(TransferAccounts.list(active_only: true), & &1.id) == [mine.id]
  end

  test "lock_for refuses an id that is no account's, however it is written" do
    transfer_account_fixture()
    huge = "99999999999999999999999"

    for id <- [huge, String.to_integer(huge), "12abc", "-1", 0, -5, "1.5"] do
      assert TransferAccounts.lock_for("transfer", id) == {:error, :transfer_account_off},
             "id #{inspect(id)}"
    end
  end
end
