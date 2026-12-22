defmodule Zahlungs.PlatformSettings do
  @moduledoc """
  What the platform operator sets for every organization: for now the bank
  account they transfer to when they ask for service balance
  (`Zahlungs.TopupRequests`). Without one, no request can be made.
  """

  alias Zahlungs.Accounts
  alias Zahlungs.Accounts.User
  alias Zahlungs.PlatformSettings.Settings
  alias Zahlungs.Repo

  @account_fields [:bank_name, :account_number, :account_holder]

  @doc "The account to transfer to (`bank_name`, `account_number`, `account_holder`), or nil."
  def topup_account, do: Settings |> Repo.get(1) |> account()

  @doc "The account in one line, \"Bank Contoh 1234567890 a.n. Pengelola Contoh\", or nil."
  def topup_account_label do
    if account = topup_account(),
      do: "#{account.bank_name} #{account.account_number} a.n. #{account.account_holder}"
  end

  @doc """
  Sets the account; all three fields blank clears it. Platform operator only,
  by the role in the database. Returns `{:ok, account | nil}`,
  `{:error, :not_platform_admin}` or `{:error, changeset}`.
  """
  def set_topup_account(%User{} = operator, attrs) do
    if Accounts.platform_admin?(operator) do
      with {:ok, settings} <-
             attrs
             |> Settings.changeset()
             |> Repo.insert(
               on_conflict: {:replace, @account_fields ++ [:updated_at]},
               conflict_target: []
             ),
           do: {:ok, account(settings)}
    else
      {:error, :not_platform_admin}
    end
  end

  defp account(%Settings{account_number: "" <> _} = settings),
    do: Map.take(settings, @account_fields)

  defp account(_none), do: nil
end
