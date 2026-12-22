defmodule Zahlungs.TopupRequestsFixtures do
  @moduledoc "The operator's account and top-up requests, with made-up data."

  alias Zahlungs.{Accounts, PlatformSettings, TopupRequests}

  @jpeg <<0xFF, 0xD8, 0xFF, 0xE0>> <> "bukti"

  @doc "Bytes that pass for a JPEG."
  def proof, do: @jpeg

  @doc "Sets the operator's account to Bank Contoh; with `nil`, clears it."
  def topup_account_fixture(
        operator,
        account \\ {"Bank Contoh", "1234567890", "Pengelola Contoh"}
      ) do
    {bank, number, holder} = account || {"", "", ""}

    {:ok, account} =
      PlatformSettings.set_topup_account(operator, %{
        "bank_name" => bank,
        "account_number" => number,
        "account_holder" => holder
      })

    account
  end

  @doc "An admin of the current organization."
  def org_admin_fixture(attrs \\ %{}) do
    {:ok, admin} = Accounts.set_user_role(Zahlungs.AccountsFixtures.user_fixture(attrs), "admin")
    admin
  end

  @doc "A waiting request of the admin's organization."
  def topup_request_fixture(admin, amount \\ "1000000", note \\ nil) do
    {:ok, request} =
      TopupRequests.submit(admin, %{"amount" => amount, "note" => note}, @jpeg)

    request
  end
end
