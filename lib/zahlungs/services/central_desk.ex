defmodule Zahlungs.Services.CentralDesk do
  @moduledoc """
  The platform operator's door to central services, those organizations sold
  through the operator's account (spec
  `docs/superpowers/specs/2026-12-23-tangani-layanan-pusat-design.md`).

  Every function takes the acting user and refuses anyone but the platform
  operator, by the role in the database (`{:error, :not_platform_admin}`). It
  reaches central services only, of any organization, whatever that sells
  through now; another service is `{:error, :not_found}`.

  What it returns has the operator's cost and the provider's own words
  (`provider_cost`, `provider_note`): never for an organization's pages.
  Nothing here sends a payment.
  """
  import Ecto.Query, warn: false

  alias Zahlungs.{Accounts, Repo, Services, ServiceWallets}
  alias Zahlungs.Accounts.User
  alias Zahlungs.Services.{Settling, Transaction}

  @max_id 9_223_372_036_854_775_807

  ## Settling

  @doc """
  What the operator may do with a service as it stands: an answer that
  contradicts it is decided first (`"refund"`, `"accept"`, `"keep"`), one
  waiting too long is marked by hand (`"mark_success"`, `"mark_failed"`), and a
  final status is corrected (`"correct_failed"`, or `"correct_success"` while
  the customer's money hasn't gone back).
  """
  def actions(%Transaction{source: "central", review_reason: reason} = service)
      when is_binary(reason) do
    case service do
      %{status: "success"} -> ["refund", "keep"]
      %{status: "failed", refunded_at: nil} -> ["accept", "keep"]
      _refunded -> ["keep"]
    end
  end

  def actions(%Transaction{source: "central", status: "success"}), do: ["correct_failed"]

  def actions(%Transaction{source: "central"} = service) do
    cond do
      Services.awaiting_too_long?(service) -> ["mark_success", "mark_failed"]
      Transaction.awaiting_refund?(service) -> ["correct_success"]
      true -> []
    end
  end

  def actions(%Transaction{}), do: []

  @doc """
  Does one of `actions/1`, with the organization's balance following in the
  same transaction. `"mark_failed"` and the corrections need a `"reason"` (the
  organization reads it); `"mark_success"` and `"correct_success"` take a
  `"token_sn"`.

  `{:ok, service}` or `{:error, :not_platform_admin | :not_found | :changed |
  :reason_required | :invalid_token_sn}`; `:changed` when the service, locked
  and read again, no longer has that action.
  """
  def act(%User{} = operator, id, action, attrs \\ %{}) do
    with {:ok, %{id: id}} <- get(operator, id),
         {:ok, input} <- input(action, attrs) do
      fn -> settle(id, operator, action, input) end
      |> Repo.retry_transaction()
      |> tap(fn
        {:ok, service} -> Services.broadcast(service)
        _ -> :ok
      end)
    end
  end

  defp input(action, attrs) do
    with {:ok, reason} <- needed_reason(action, attrs["reason"]),
         {:ok, token_sn} <- Settling.token_sn(attrs["token_sn"]),
         do: {:ok, %{reason: reason, token_sn: token_sn}}
  end

  defp needed_reason(action, text)
       when action in ["mark_failed", "correct_failed", "correct_success"],
       do: Settling.reason(text)

  defp needed_reason(_action, _text), do: {:ok, nil}

  # The service's row alone is locked first (not its store and organization,
  # which sales lock too), the balance last.
  defp settle(id, operator, action, input) do
    Repo.one!(from t in Transaction, where: t.id == ^id, select: t.id, lock: "FOR UPDATE")
    service = id |> query() |> Repo.one!()

    with true <- action in actions(service),
         {:ok, changeset} <- change(action, service, operator, input),
         {:ok, settled} <- Repo.update(changeset),
         {:ok, followed} <- ServiceWallets.follow(settled, service.store.organization_id) do
      followed
    else
      false -> Repo.rollback(:changed)
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp change("refund", service, operator, _), do: Settling.review(service, operator, :refund)
  defp change("accept", service, operator, _), do: Settling.review(service, operator, :success)
  defp change("keep", service, operator, _), do: Settling.review(service, operator, :keep)

  defp change("mark_success", service, operator, %{token_sn: sn}),
    do: Settling.mark(service, operator, {:success, sn})

  defp change("mark_failed", service, operator, %{reason: reason}),
    do: Settling.mark(service, operator, {:failed, reason})

  defp change("correct_failed", service, operator, %{reason: reason}),
    do: Settling.correct(service, operator, "failed", reason, nil)

  defp change("correct_success", service, operator, %{reason: reason, token_sn: sn}),
    do: Settling.correct(service, operator, "success", reason, sn)

  @doc """
  What `action` would do to the money, to tell before it is done:
  `{:ok, %{wallet: :returned | :cut | :none, amount: harga_usaha,
  balance_after: balance, refund?: boolean}}`, `refund?` when the customer's
  money will wait to go back.
  """
  def effect(%User{} = operator, %Transaction{} = service, action) do
    with {:ok, service} <- get(operator, service.id) do
      balance = ServiceWallets.balance(service.store.organization_id)
      to = target(action, service)

      wallet =
        case {to, service.wallet_charged} do
          {"failed", true} -> :returned
          {"success", false} -> :cut
          _as_it_is -> :none
        end

      {:ok,
       %{
         wallet: wallet,
         amount: service.cost,
         balance_after: moved(balance, wallet, service.cost),
         refund?: to == "failed" and service.status != "failed"
       }}
    end
  end

  @doc "The status `action` leaves `service` with."
  def target(action, _service) when action in ["refund", "mark_failed", "correct_failed"],
    do: "failed"

  def target(action, _service) when action in ["accept", "mark_success", "correct_success"],
    do: "success"

  def target(_keep, service), do: service.status

  defp moved(balance, :returned, amount), do: Decimal.add(balance, amount)
  defp moved(balance, :cut, amount), do: Decimal.sub(balance, amount)
  defp moved(balance, :none, _amount), do: balance

  ## Reading

  @doc "A central service with its store and organization, by its id or the id's text."
  def get(%User{} = operator, id) do
    with :ok <- check_operator(operator),
         {:ok, id} when id in 1..@max_id//1 <- Ecto.Type.cast(:id, id),
         %Transaction{} = service <- Repo.one(query(id)) do
      {:ok, service}
    else
      {:error, :not_platform_admin} = refused -> refused
      _ -> {:error, :not_found}
    end
  end

  defp query(id), do: where(central(), [t], t.id == ^id)

  # Joined, not preloaded: a store read on its own belongs to an organization,
  # and the operator is in none.
  defp central do
    from t in Transaction,
      as: :service,
      join: s in assoc(t, :store),
      as: :store,
      join: o in assoc(s, :organization),
      as: :organization,
      where: t.source == "central",
      preload: [store: {s, organization: o}],
      select_merge: %{provider_cost: t.provider_cost, provider_note: t.provider_note}
  end

  defp check_operator(user) do
    if Accounts.platform_admin?(user), do: :ok, else: {:error, :not_platform_admin}
  end
end
