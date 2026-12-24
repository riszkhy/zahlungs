defmodule Zahlungs.Deposits.Desk do
  @moduledoc """
  The platform operator's door to an organization's deposit accounts, and the
  only way to change one or to choose which one a store sells services from.
  An organization's admin does the daily work on them (`Zahlungs.Deposits`).

  There is no function that makes an account: services sold from now on go
  through central services (`Zahlungs.CentralServices`); these are the accounts
  that organizations had before.

  Every function takes the operator first and reads their role from the
  database (`{:error, :not_platform_admin}`). Ids may be integers or their
  text; one that isn't of the given organization is `{:error, :not_found}`.
  """

  import Ecto.Query, warn: false

  alias Zahlungs.{Deposits, Repo, Services, ServiceWallets}
  alias Zahlungs.Accounts.User
  alias Zahlungs.Deposits.Account
  alias Zahlungs.Stores.Store

  # What a bigint id can hold.
  @max_id 9_223_372_036_854_775_807

  @doc """
  The organization's accounts by name, each with its estimated balance and how
  many stores sell from it, and the organization's stores by name.
  """
  def overview(%User{} = operator, organization_id) do
    with {:ok, organization} <- ServiceWallets.get_organization(operator, organization_id) do
      stores = Repo.all(from(s in Store, order_by: [s.name, s.id]), org_id: organization.id)
      used = Enum.frequencies_by(stores, & &1.deposit_account_id)

      accounts =
        from(a in Account, order_by: [a.name, a.id])
        |> Repo.all(org_id: organization.id)
        |> Enum.map(
          &%{
            account: &1,
            balance: Deposits.estimated_balance(&1),
            stores: Map.get(used, &1.id, 0)
          }
        )

      {:ok, %{organization: organization, accounts: accounts, stores: stores}}
    end
  end

  @doc "How many accounts the organization has."
  def count_accounts(%User{} = operator, organization_id) do
    with {:ok, organization} <- ServiceWallets.get_organization(operator, organization_id),
         do: {:ok, Repo.aggregate(Account, :count, org_id: organization.id)}
  end

  @doc """
  The organization's active stores, by name, that have no active account: they
  can't sell services through an account of their own.
  """
  def stores_without_account(%User{} = operator, organization_id) do
    with {:ok, organization} <- ServiceWallets.get_organization(operator, organization_id) do
      {:ok,
       Repo.all(
         from(s in Store,
           left_join: a in Account,
           on: a.id == s.deposit_account_id and a.active,
           where: s.active and is_nil(a.id),
           order_by: [s.name, s.id]
         ),
         org_id: organization.id
       )}
    end
  end

  @doc """
  Asks the provider whether the account works, with what is stored:
  `{:ok, balance}` (nil when it has none to tell), `{:error, message}`,
  `{:error, :credentials}` when they can't be read, or `{:error, :manual}`.
  """
  def check(%User{} = operator, organization_id, id) do
    with {:ok, account} <- get_account(operator, organization_id, id) do
      case Deposits.provider(account) do
        {:ok, adapter, credentials} -> Deposits.ask_balance(adapter, credentials)
        :manual -> {:error, :manual}
        {:error, :credentials} -> {:error, :credentials}
      end
    end
  end

  @doc "One of the organization's accounts."
  def get_account(%User{} = operator, organization_id, id) do
    with {:ok, organization} <- ServiceWallets.get_organization(operator, organization_id),
         do: find(Account, organization.id, id)
  end

  @doc """
  Changes an account (see `Zahlungs.Deposits.Account.changeset/2`; a blank
  credential keeps what is stored now, also when another tab saved it since).
  """
  def update_account(%User{} = operator, organization_id, id, attrs) do
    within(operator, organization_id, fn organization ->
      with {:ok, account} <- find(lock(Account, "FOR UPDATE"), organization.id, id),
           do: account |> Account.changeset(attrs) |> Repo.update()
    end)
  end

  @doc """
  Makes an account the one the store sells services from; nil or "" for none.
  It must be active (`{:error, :inactive_account}`), unless the store already
  sells from it.
  """
  def assign_store(%User{} = operator, organization_id, store_id, account_id) do
    within(operator, organization_id, fn organization ->
      with {:ok, store} <- find(lock(Store, "FOR UPDATE"), organization.id, store_id),
           {:ok, account_id} <- assignable(store, account_id),
           do: store |> Store.deposit_account_changeset(account_id) |> Repo.update()
    end)
  end

  defp assignable(_store, none) when none in [nil, ""], do: {:ok, nil}

  defp assignable(%Store{deposit_account_id: current} = store, id) do
    case find(Account, store.organization_id, id) do
      {:ok, %Account{active: false, id: id}} when id != current -> {:error, :inactive_account}
      {:ok, account} -> {:ok, account.id}
      {:error, reason} -> {:error, reason}
    end
  end

  defp find(query, organization_id, id) do
    with {:ok, id} <- parse_id(id),
         %{} = row <- Repo.one(where(query, id: ^id), org_id: organization_id) do
      {:ok, row}
    else
      _ -> {:error, :not_found}
    end
  end

  defp parse_id(id) when is_integer(id) and id > 0 and id <= @max_id, do: {:ok, id}

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {n, ""} -> parse_id(n)
      _ -> :error
    end
  end

  defp parse_id(_id), do: :error

  # Runs `fun` with the organization in one transaction; its error undoes it.
  # Open cashier screens hear of what was changed.
  defp within(operator, organization_id, fun) do
    with {:ok, organization} <- ServiceWallets.get_organization(operator, organization_id),
         {:ok, row} <- Repo.transaction(fn -> organization |> fun.() |> row_or_rollback() end) do
      Services.announce_selling(organization.id)
      {:ok, row}
    end
  end

  defp row_or_rollback({:ok, row}), do: row
  defp row_or_rollback({:error, reason}), do: Repo.rollback(reason)
end
