defmodule Zahlungs.CentralServices.ProviderBalance do
  @moduledoc """
  The platform operator's own balance at the provider, which pays for every
  central service (spec
  `docs/superpowers/specs/2026-12-24-peringatan-saldo-sbi-design.md`): what the
  provider last said, and when it is time to warn. It only warns: no sale is
  refused because of it.

  Kept on the one row of `Zahlungs.CentralServices.Account`. For the platform
  operator only, by the role in the database (`{:error, :not_platform_admin}`);
  an organization never sees it.
  """
  import Ecto.Query, warn: false

  alias Zahlungs.{CentralServices, LowBalanceLimit, Repo}
  alias Zahlungs.Accounts.User
  alias Zahlungs.CentralServices.Account
  alias Zahlungs.Organizations.Organization

  # For how long checks must keep failing before it is worth a warning.
  @failing_seconds 3600

  @topic "central_services:balance"

  @doc """
  The one rule: `:unreachable` (the balance can't be checked, for an hour or
  more, so the last one says little), `:empty`, `:low` (below the limit) or nil.
  Without an active organization on central services (`selling?`) nothing is
  bought, and there is nothing to warn of.
  """
  def level(%Account{} = account, true, now) do
    cond do
      failing?(account.balance_failing_since, now) -> :unreachable
      is_nil(account.balance) -> nil
      not Decimal.positive?(account.balance) -> :empty
      Decimal.lt?(account.balance, account.low_balance_limit) -> :low
      true -> nil
    end
  end

  def level(_account, _selling?, _now), do: nil

  defp failing?(nil, _now), do: false
  defp failing?(since, now), do: NaiveDateTime.diff(now, since) >= @failing_seconds

  @doc """
  `{:ok, %{level:, balance:, checked_at:, failing_since:, error:, limit:}}`, or
  `{:ok, nil}` without an account. `balance` and `checked_at` are of the last
  check that worked, `failing_since` and `error` of those that failed since.
  """
  def status(%User{} = operator) do
    with {:ok, %Account{} = account} <- CentralServices.get_account(operator) do
      {:ok,
       %{
         level: level(account, selling?(), NaiveDateTime.utc_now()),
         balance: account.balance,
         checked_at: account.balance_checked_at,
         failing_since: account.balance_failing_since,
         error: account.balance_error,
         limit: account.low_balance_limit
       }}
    end
  end

  defp selling? do
    Repo.exists?(
      from o in Organization, where: o.status == "active" and o.service_source == "central"
    )
  end

  @doc """
  The balance below which the operator is warned: whole rupiah from 0 to
  1.000.000.000. `{:ok, account}`, `{:error, :no_account}` or a changeset.
  """
  def set_limit(%User{} = operator, amount) do
    with {:ok, %Account{} = account} <- CentralServices.get_account(operator),
         {:ok, account} <-
           account |> LowBalanceLimit.changeset(%{low_balance_limit: amount}) |> Repo.update() do
      announce()
      {:ok, account}
    else
      {:ok, nil} -> {:error, :no_account}
      error -> error
    end
  end

  @doc "Whenever `status/1` may have changed, the caller gets `:provider_balance_changed`."
  def subscribe, do: Phoenix.PubSub.subscribe(Zahlungs.PubSub, @topic)

  @doc false
  def announce,
    do: Phoenix.PubSub.broadcast(Zahlungs.PubSub, @topic, :provider_balance_changed)
end
