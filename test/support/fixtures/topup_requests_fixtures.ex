defmodule Zahlungs.TopupRequestsFixtures do
  @moduledoc "The operator's account and top-up requests, with made-up data."

  alias Zahlungs.{Accounts, TopupAccounts, TopupRequests}

  @jpeg <<0xFF, 0xD8, 0xFF, 0xE0>> <> "bukti"

  @doc "Bytes that pass for a JPEG."
  def proof, do: @jpeg

  @doc """
  Makes Bank Contoh the operator's only account; with `nil`, there is none.
  What the database already had goes, until the test's transaction is undone.
  """
  def topup_account_fixture(
        operator,
        account \\ {"Bank Contoh", "1234567890", "Pengelola Contoh"}
      ) do
    Zahlungs.Repo.delete_all(TopupAccounts.Account)
    if account, do: another_topup_account_fixture(operator, account)
  end

  @doc "Adds an account beside those there are."
  def another_topup_account_fixture(
        operator,
        {bank, number, holder} \\ {"Bank Lain", "9876543210", "Pengelola Contoh"}
      ) do
    {:ok, account} =
      TopupAccounts.create(operator, %{
        "bank_name" => bank,
        "account_number" => number,
        "account_holder" => holder
      })

    account
  end

  @doc "The first active account, as a popup would show it, or nil."
  def shown_account, do: List.first(TopupAccounts.list(active_only: true))

  @doc "An admin of the current organization."
  def org_admin_fixture(attrs \\ %{}) do
    {:ok, admin} = Accounts.set_user_role(Zahlungs.AccountsFixtures.user_fixture(attrs), "admin")
    admin
  end

  @doc "A waiting request of the admin's organization."
  def topup_request_fixture(admin, amount \\ "1000000", note \\ nil) do
    {:ok, request} =
      TopupRequests.submit(admin, %{"amount" => amount, "note" => note}, @jpeg, shown_account())

    request
  end
end
