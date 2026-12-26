defmodule Zahlungs.TopupAccounts do
  @moduledoc """
  The platform operator's bank accounts, one list for every organization: what
  they transfer to when they ask for service balance
  (`Zahlungs.TopupRequests`). Without an active one, no request can be made.
  Accounts are deactivated, never deleted; a request copies its account's
  `label/1`. (`Zahlungs.TransferAccounts` are the organizations' own, for their
  customers.)

  Only the platform operator writes, by the role in the database
  (`:not_platform_admin`).
  """
  import Ecto.Query

  alias Zahlungs.Accounts
  alias Zahlungs.Accounts.User
  alias Zahlungs.Repo
  alias Zahlungs.TopupAccounts.Account

  @doc "The accounts by bank and number; `active_only: true` drops inactive ones."
  def list(opts \\ []) do
    query = from a in Account, order_by: [a.bank_name, a.account_number]
    query = if opts[:active_only], do: where(query, [a], a.active), else: query
    Repo.all(query)
  end

  @doc "Whether there is an account to transfer to."
  def any_active?, do: Repo.exists?(from a in Account, where: a.active)

  @doc ~S'An account in one line: `"Bank Contoh 1234567890 a.n. Pengelola Contoh"`.'
  def label(account),
    do: "#{account.bank_name} #{account.account_number} a.n. #{account.account_holder}"

  @doc "Adds an account: `{:ok, account}` or `{:error, changeset | :not_platform_admin}`."
  def create(%User{} = operator, attrs) do
    with :ok <- check_operator(operator),
         do: %Account{} |> Account.changeset(attrs) |> Repo.insert()
  end

  @doc "Changes an account's bank, number or holder. Also `{:error, :not_found}`."
  def update(%User{} = operator, id, attrs) do
    with :ok <- check_operator(operator),
         {:ok, account} <- fetch(id),
         do: account |> Account.changeset(attrs) |> Repo.update()
  end

  @doc "Turns an account on or off. Also `{:error, :not_found}`."
  def set_active(%User{} = operator, id, active) when is_boolean(active) do
    with :ok <- check_operator(operator),
         {:ok, account} <- fetch(id),
         do: account |> Ecto.Changeset.change(active: active) |> Repo.update()
  end

  # Among the few there are, so any text is a safe id.
  defp fetch(id) do
    case Enum.find(list(), &(to_string(&1.id) == to_string(id))) do
      nil -> {:error, :not_found}
      account -> {:ok, account}
    end
  end

  defp check_operator(user) do
    if Accounts.platform_admin?(user), do: :ok, else: {:error, :not_platform_admin}
  end
end
