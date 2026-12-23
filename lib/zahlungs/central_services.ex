defmodule Zahlungs.CentralServices do
  @moduledoc """
  Central services, stage 2 (spec
  `docs/superpowers/specs/2026-12-23-layanan-pusat-design.md`): the platform
  operator's one account at the provider. **No service sale uses it yet**:
  organizations sell through their own deposit accounts.

  Every function takes the acting user and refuses anyone but the platform
  operator, by the role in the database (`{:error, :not_platform_admin}`).
  """

  alias Zahlungs.{Accounts, Deposits, Repo}
  alias Zahlungs.Accounts.User
  alias Zahlungs.CentralServices.Account
  alias Zahlungs.Deposits.Credentials
  alias Zahlungs.Services.Provider

  ## The account

  @doc "The account, `{:ok, account | nil}`."
  def get_account(%User{} = operator) do
    with :ok <- check_operator(operator), do: {:ok, Repo.get(Account, 1)}
  end

  @doc """
  Saves the account: `"provider"` and `"credentials"` (a map; a blank one keeps
  what is stored for that provider). `{:ok, account}` or `{:error, changeset}`.
  """
  def save_account(%User{} = operator, attrs) do
    with {:ok, stored} <- get_account(operator) do
      stored
      |> Account.changeset(attrs)
      |> Repo.insert(
        on_conflict: {:replace, [:provider, :credentials, :updated_at]},
        conflict_target: []
      )
    end
  end

  @doc "The adapter and the decrypted credentials, or `{:error, :credentials}`."
  def connection(%Account{provider: key, credentials: encrypted}) do
    with {:ok, adapter} <- Provider.adapter(key),
         {:ok, credentials} <- Credentials.decrypt(encrypted) do
      {:ok, adapter, credentials}
    else
      _ -> {:error, :credentials}
    end
  end

  @doc "The stored credentials that aren't secret (SBI: the member ID)."
  def public_values(%Account{} = account) do
    public = for {key, _label, :text} <- Deposits.credential_fields(account.provider), do: key

    case connection(account) do
      {:ok, _adapter, credentials} -> Map.take(credentials, public)
      {:error, :credentials} -> %{}
    end
  end

  @doc """
  Asks the provider whether the account works: `{:ok, balance}` (nil when it
  has none to tell), or `{:error, reason}`, `:no_account` or a message.
  """
  def check(%User{} = operator) do
    with {:ok, %Account{} = account} <- get_account(operator),
         {:ok, adapter, credentials} <- connection(account) do
      if Code.ensure_loaded?(adapter) and function_exported?(adapter, :balance, 1),
        do: adapter.balance(credentials),
        else: with(:ok <- adapter.ping(credentials), do: {:ok, nil})
    else
      {:ok, nil} -> {:error, :no_account}
      {:error, :credentials} -> {:error, "Kredensial tidak bisa dibaca. Isi ulang kredensialnya."}
      error -> error
    end
  end

  defp check_operator(user) do
    if Accounts.platform_admin?(user), do: :ok, else: {:error, :not_platform_admin}
  end
end
