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

  alias Zahlungs.{Accounts, LocalTime, Repo, Services, ServiceWallets}
  alias Zahlungs.Accounts.User
  alias Zahlungs.Services.{Reconciliation, Settling, Transaction}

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
  and read again, no longer has that action, or is no longer as in `seen` (the
  service the operator decided on).
  """
  def act(%User{} = operator, id, action, attrs \\ %{}, seen \\ nil) do
    with {:ok, %{id: id}} <- get(operator, id),
         {:ok, input} <- input(action, attrs) do
      fn -> settle(id, operator, action, input, seen) end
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
  defp settle(id, operator, action, input, seen) do
    Repo.one!(from t in Transaction, where: t.id == ^id, select: t.id, lock: "FOR UPDATE")
    service = id |> query() |> Repo.one!()

    with true <- as_seen?(service, seen) and action in actions(service),
         {:ok, changeset} <- change(action, service, operator, input),
         {:ok, settled} <- Repo.update(changeset),
         {:ok, followed} <- ServiceWallets.follow(settled, service.store.organization_id) do
      followed
    else
      false -> Repo.rollback(:changed)
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  # The same action can mean something else by now ("keep" a success, then a
  # failure), so what the operator decided on must still be so.
  defp as_seen?(_service, nil), do: true

  defp as_seen?(service, seen),
    do:
      Enum.all?([:status, :review_reason, :sent_at], &(Map.get(service, &1) == Map.get(seen, &1)))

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

  @doc """
  The services that need the operator, `{:ok, services}`: those in review,
  then those waiting too long for the provider, the longest waiting first.
  """
  def attention(%User{} = operator, now \\ NaiveDateTime.utc_now()) do
    with :ok <- check_operator(operator) do
      {:ok,
       central()
       |> needing_attention(now)
       |> order_by([t],
         asc: is_nil(t.review_reason),
         asc: fragment("IF(? IS NULL, ?, ?)", t.review_reason, t.inserted_at, t.updated_at),
         asc: t.id
       )
       |> Repo.all()}
    end
  end

  @doc "How many services `attention/2` lists."
  def count_attention(%User{} = operator, now \\ NaiveDateTime.utc_now()) do
    with :ok <- check_operator(operator),
         do: {:ok, central() |> needing_attention(now) |> count_rows()}
  end

  # The same rule as `Services.awaiting_too_long?/2`.
  defp needing_attention(query, now) do
    late = NaiveDateTime.add(now, -Services.settle_by_hand_after())

    where(
      query,
      [t],
      not is_nil(t.review_reason) or
        (t.channel == "api" and t.status == "processing" and t.inserted_at <= ^late)
    )
  end

  @doc """
  Every central service, newest first. Options: `:date_from` / `:date_to`
  (days of the default zone), `:organization_id`, `:status`, `:search` (part of
  the number or the code), `:limit` / `:offset`.
  """
  def list(%User{} = operator, opts \\ []) do
    with :ok <- check_operator(operator) do
      {:ok,
       opts
       |> filtered()
       |> order_by([t], desc: t.inserted_at, desc: t.id)
       |> limit(^Keyword.get(opts, :limit, 25))
       |> offset(^Keyword.get(opts, :offset, 0))
       |> Repo.all()}
    end
  end

  @doc "How many services `list/2` has with the same filters."
  def count(%User{} = operator, opts \\ []) do
    with :ok <- check_operator(operator), do: {:ok, opts |> filtered() |> count_rows()}
  end

  defp count_rows(query),
    do: query |> exclude(:preload) |> exclude(:select) |> Repo.aggregate(:count)

  defp filtered(opts) do
    central()
    |> on_days(opts[:date_from], opts[:date_to])
    |> of_organization(opts[:organization_id])
    |> with_status(opts[:status])
    |> Services.search_transactions(opts[:search])
  end

  defp on_days(query, %Date{} = from, %Date{} = to) do
    {start, finish} = LocalTime.day_range(from, to)
    where(query, [t], t.inserted_at >= ^start and t.inserted_at <= ^finish)
  end

  defp on_days(query, _from, _to), do: query

  defp of_organization(query, nil), do: query
  defp of_organization(query, id), do: where(query, [organization: o], o.id == ^id)

  defp with_status(query, status) when status in [nil, ""], do: query
  defp with_status(query, status), do: where(query, [t], t.status == ^status)

  @doc "The organizations that have a central service, `{:ok, [{name, id}]}` by name."
  def organizations(%User{} = operator) do
    with :ok <- check_operator(operator) do
      {:ok,
       Repo.all(
         from t in Transaction,
           join: s in assoc(t, :store),
           join: o in assoc(s, :organization),
           where: t.source == "central",
           distinct: true,
           order_by: [o.name, o.id],
           select: {o.name, o.id}
       )}
    end
  end

  ## Asking the provider

  @doc """
  Asks SBI about a sent service, whatever its status: a processing one is
  settled by a final answer, a final one that it contradicts goes to review.
  `{:ok, service}` as it is then, or `{:error, :not_platform_admin | :not_found |
  :not_sent}`. Never sends.
  """
  def recheck(%User{} = operator, id) do
    with {:ok, service} <- sent(operator, id) do
      staying_out(fn -> Services.ask_again(service) end)
      get(operator, service.id)
    end
  end

  @doc """
  Matches the central services of `date` (a day of the default zone) with
  SBI's history of it: `{:ok, %{rows: rows, summary: summary, date: date}}` as
  `Services.reconcile/4`, with the services' stores and organizations, or
  `{:error, :not_platform_admin | :no_account | :future_date | :credentials |
  :unsupported | :unavailable}`. Nothing is stored and no service changes.
  """
  def reconcile(%User{} = operator, %Date{} = date, today \\ LocalTime.today()) do
    with :ok <- check_operator(operator),
         do: Reconciliation.run_central(where(central(), [t], t.channel == "api"), date, today)
  end

  @doc """
  `recheck/2` for a row of `reconcile/3`: `{:ok, row}` worked out again, with
  SBI's final answer in place of its history row, or `recheck/2`'s errors.
  """
  def recheck_row(%User{} = operator, %{ours: %Transaction{id: id}, theirs: theirs}) do
    with {:ok, service} <- sent(operator, id) do
      theirs = staying_out(fn -> Services.ask_again(service, theirs) end)
      {:ok, service} = get(operator, id)
      {:ok, Reconciliation.classify(service, theirs)}
    end
  end

  @doc "A row of `reconcile/3` with its service as it is now."
  def reload_row(%User{} = operator, %{ours: %Transaction{id: id}, theirs: theirs}) do
    with {:ok, service} <- get(operator, id),
         do: {:ok, Reconciliation.classify(service, theirs)}
  end

  defp sent(operator, id) do
    case get(operator, id) do
      {:ok, %{sent_at: nil}} -> {:error, :not_sent}
      other -> other
    end
  end

  # Asking enters the organization of the service's store; the operator's
  # process must not stay in it.
  defp staying_out(fun) do
    organization_id = Repo.get_org_id()

    try do
      fun.()
    after
      Repo.put_org_id(organization_id)
    end
  end

  @doc "Subscribes the calling process to `{:service_changed, id}` of every central service."
  def subscribe, do: Services.subscribe_central()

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
