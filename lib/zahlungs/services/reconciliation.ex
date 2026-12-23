defmodule Zahlungs.Services.Reconciliation do
  @moduledoc """
  Matching api services with the provider's transaction history for one day
  (spec `docs/superpowers/specs/2026-11-12-rekonsiliasi-layanan-design.md`):
  those of one deposit account (`run/4`, through `Zahlungs.Services`), or every
  central service (`run_central/3`, through `Services.CentralDesk`).

  `classify/2`, `compare/3` and `summarize/1` are pure. Each service and each
  history row ends up in exactly one row, of one kind:

  - `:follow` — processing here, final at the provider.
  - `:conflict` — successful here and failed (or refunded) there, or the other
    way round.
  - `:pending_there` — final here, still pending at the provider.
  - `:ours_only` — sent, but not in the provider's history.
  - `:cost_diff` — successful on both sides at a different cost.
  - `:theirs_only` — a history row no service of the account has the ref of.
  - `:own_account` — only among central services: a history row an
    organization's own service has the ref of, the same provider account being
    used in both places.
  - `:matched` — the same final status (and cost), or pending on both sides.

  A refund at the provider counts as a failure. Inquiry rows are left out, and
  of several rows for one ref the latest is used. Services never sent are left
  out. Nothing here changes a service: fixes go through `Services.recheck_row/2`.
  """

  import Ecto.Query, warn: false

  alias Zahlungs.{Accounts, CentralServices, Deposits, LocalTime, Repo}
  alias Zahlungs.Deposits.Account
  alias Zahlungs.Services.Transaction

  @max_pages 20

  @kinds [:follow, :conflict, :pending_there, :ours_only, :cost_diff, :theirs_only, :matched]

  @order List.insert_at(@kinds, -2, :own_account)

  @doc "The kinds of a deposit account's report, in the order rows are listed."
  def kinds, do: @kinds

  @doc """
  The rows for a day: `services` (the account's api services of that day, and
  any other of the account whose ref is in `day`), the provider's history of
  that `day`, and of the `next_day` (only used to find services of the day
  that aren't in `day`). Rows that don't match come first. `own_refs` are the
  refs of organizations' own services, for the central report.
  """
  def compare(services, day, next_day, own_refs \\ MapSet.new()) do
    services = Enum.reject(services, &is_nil(&1.sent_at))
    {day_by_ref, day_blank} = latest_by_ref(day)
    {next_by_ref, _blank} = latest_by_ref(next_day)

    ours_refs = for %{ref_id: ref} <- services, is_binary(ref), into: MapSet.new(), do: ref

    ours_rows =
      for service <- services do
        theirs =
          case service.ref_id do
            ref when is_binary(ref) -> Map.get(day_by_ref, ref) || Map.get(next_by_ref, ref)
            _ -> nil
          end

        classify(service, theirs)
      end

    theirs_rows =
      for row <- Map.values(day_by_ref) ++ day_blank,
          not MapSet.member?(ours_refs, row.ref || ""),
          do: unknown_here(row, own_refs)

    rows = Enum.sort_by(ours_rows ++ theirs_rows, &sort_key/1)
    %{rows: rows, summary: summarize(rows)}
  end

  defp unknown_here(row, own_refs) do
    unknown = classify(nil, row)
    if MapSet.member?(own_refs, row.ref), do: %{unknown | kind: :own_account}, else: unknown
  end

  # Inquiry rows out; one row per ref, the latest (a row without a time is the
  # oldest). Rows without a ref are kept apart: they never match anything.
  defp latest_by_ref(rows) do
    rows = Enum.reject(rows, & &1.inquiry?)
    {blank, with_ref} = Enum.split_with(rows, &is_nil(&1.ref))

    by_ref =
      with_ref
      |> Enum.group_by(& &1.ref)
      |> Map.new(fn {ref, rows} -> {ref, Enum.max_by(rows, &seconds(&1.at))} end)

    {by_ref, blank}
  end

  @doc """
  The row for a service and its history row (either may be `nil`). `our_cost`
  is what the provider's charge is compared with: a central service's
  `provider_cost` (which must have been selected), since its `cost` is what
  the organization paid the operator.
  """
  def classify(ours, theirs) do
    %{
      kind: kind(ours, theirs),
      ref: (ours && ours.ref_id) || (theirs && theirs.ref),
      ours: ours,
      our_cost: our_cost(ours),
      theirs: theirs,
      in_review?: in_review?(ours)
    }
  end

  defp our_cost(nil), do: nil
  defp our_cost(%Transaction{source: "central"} = ours), do: ours.provider_cost
  defp our_cost(ours), do: ours.cost

  defp kind(nil, _theirs), do: :theirs_only
  defp kind(%Transaction{}, nil), do: :ours_only

  defp kind(%Transaction{status: "processing"}, %{status: :pending}), do: :matched
  defp kind(%Transaction{status: "processing"}, _theirs), do: :follow
  defp kind(%Transaction{}, %{status: :pending}), do: :pending_there

  defp kind(%Transaction{status: "success"} = ours, %{status: :success} = theirs) do
    our_cost = our_cost(ours)

    if is_nil(theirs.cost) or (our_cost && Decimal.equal?(our_cost, theirs.cost)),
      do: :matched,
      else: :cost_diff
  end

  defp kind(%Transaction{status: "success"}, _failed_or_refunded), do: :conflict
  defp kind(%Transaction{status: "failed"}, %{status: :success}), do: :conflict
  defp kind(%Transaction{status: "failed"}, _failed_or_refunded), do: :matched

  defp in_review?(%Transaction{review_reason: reason}) when is_binary(reason),
    do: String.trim(reason) != ""

  defp in_review?(_ours), do: false

  @doc """
  How many rows of each kind, the cost difference (the provider's charge minus
  ours, over `:cost_diff` rows that have ours) and what the provider charged for successful
  rows that have no service here.
  """
  def summarize(rows) do
    counts = Map.new(@kinds, &{&1, 0})

    %{
      counts: Enum.reduce(rows, counts, &Map.update(&2, &1.kind, 1, fn n -> n + 1 end)),
      cost_difference:
        sum(
          for %{kind: :cost_diff, our_cost: %Decimal{} = ours} = row <- rows,
              do: diff(row.theirs.cost, ours)
        ),
      theirs_only_total:
        sum(
          for %{kind: :theirs_only, theirs: %{status: :success}} = row <- rows,
              do: row.theirs.cost
        )
    }
  end

  defp diff(theirs, ours), do: Decimal.sub(theirs || 0, ours || 0)

  defp sum(amounts), do: Enum.reduce(amounts, Decimal.new(0), &Decimal.add(&2, &1 || 0))

  defp sort_key(row) do
    time = (row.ours && row.ours.inserted_at) || (row.theirs && row.theirs.at)
    {Enum.find_index(@order, &(&1 == row.kind)), seconds(time), row.ref || ""}
  end

  defp seconds(nil), do: 0

  defp seconds(%NaiveDateTime{} = time),
    do: time |> NaiveDateTime.to_gregorian_seconds() |> elem(0)

  @doc """
  The report for `account` on `date` (a day of the default zone, WIB), asked
  by `admin`. Everything is checked before the provider is asked; then every
  page of that day's history is read (at most #{@max_pages}), and the next
  day's only when a service of the day was sent but isn't in it. One page that
  fails fails the whole report: a report is never shown half read.
  """
  def run(admin, %Account{} = account, %Date{} = date, %Date{} = today) do
    with :ok <- check_admin(admin, account),
         :ok <- check_date(date, today),
         {:ok, adapter, credentials} <- connection(account) do
      report({adapter, credentials}, of_account(account), date, today, fn _day -> MapSet.new() end)
    end
  end

  @doc """
  The same for the central services in `query` (its first binding), against
  the platform operator's account. The caller has checked the operator.
  `{:error, :no_account}` when there is none.
  """
  def run_central(query, %Date{} = date, %Date{} = today) do
    with :ok <- check_date(date, today),
         :ok <- if(CentralServices.provider_key(), do: :ok, else: {:error, :no_account}),
         {:ok, adapter, credentials} <- CentralServices.provider_connection(),
         {:ok, adapter, credentials} <- with_history(adapter, credentials) do
      report({adapter, credentials}, query, date, today, &own_refs/1)
    end
  end

  defp report({adapter, credentials}, query, date, today, own_refs) do
    with {:ok, day} <- history(adapter, credentials, date) do
      services = services(query, date, day)

      with {:ok, next_day} <- next_day(adapter, credentials, date, today, services, day) do
        {:ok, services |> compare(day, next_day, own_refs.(day)) |> Map.put(:date, date)}
      end
    end
  end

  # Which refs of the day's history are services organizations sold through
  # their own deposit accounts.
  defp own_refs(day) do
    from(t in Transaction, where: t.source == "own" and t.ref_id in ^refs(day), select: t.ref_id)
    |> Repo.all()
    |> MapSet.new()
  end

  defp refs(day), do: day |> Enum.map(& &1.ref) |> Enum.reject(&is_nil/1) |> Enum.uniq()

  # The role from the database, not from the socket, and the account of the
  # admin's own organization.
  defp check_admin(admin, account) do
    user = Accounts.get_user!(admin.id)

    if Accounts.admin?(user) and user.organization_id == account.organization_id,
      do: :ok,
      else: {:error, :not_admin}
  end

  defp check_date(date, today) do
    if Date.compare(date, today) == :gt, do: {:error, :future_date}, else: :ok
  end

  defp connection(%Account{mode: "api"} = account) do
    with {:ok, adapter, credentials} <- Deposits.connection(account),
         do: with_history(adapter, credentials)
  end

  defp connection(_manual), do: {:error, :unsupported}

  defp with_history(adapter, credentials) do
    if Code.ensure_loaded?(adapter) and function_exported?(adapter, :history, 3),
      do: {:ok, adapter, credentials},
      else: {:error, :unsupported}
  end

  # Every page of a day, in order; any error (or too many pages) is the
  # whole day's.
  defp history(adapter, credentials, date) do
    case adapter.history(credentials, date, 1) do
      {:ok, %{last_page: last}} when last > @max_pages ->
        {:error, :unavailable}

      {:ok, %{rows: rows, last_page: last}} ->
        Enum.reduce_while(2..last//1, {:ok, rows}, &next_page(adapter, credentials, date, &1, &2))

      _error ->
        {:error, :unavailable}
    end
  end

  defp next_page(adapter, credentials, date, page, {:ok, rows}) do
    case adapter.history(credentials, date, page) do
      {:ok, %{rows: more}} -> {:cont, {:ok, rows ++ more}}
      _error -> {:halt, {:error, :unavailable}}
    end
  end

  defp of_account(account) do
    from t in Transaction, where: t.deposit_account_id == ^account.id and t.channel == "api"
  end

  # Those of `query` made that day, and any other of it whose ref is in the
  # day's history.
  defp services(query, date, day) do
    {from, to} = LocalTime.day_range(date, date)

    Repo.all(
      from t in query,
        where: (t.inserted_at >= ^from and t.inserted_at <= ^to) or t.ref_id in ^refs(day),
        order_by: t.id
    )
  end

  # Today has no next day yet: a service not in today's history is ours_only.
  defp next_day(_adapter, _credentials, today, today, _services, _day), do: {:ok, []}

  defp next_day(adapter, credentials, date, _today, services, day) do
    found = for %{ref: ref, inquiry?: false} <- day, is_binary(ref), into: MapSet.new(), do: ref

    missing? =
      Enum.any?(services, fn service ->
        service.sent_at && is_binary(service.ref_id) && not MapSet.member?(found, service.ref_id)
      end)

    if missing?, do: history(adapter, credentials, Date.add(date, 1)), else: {:ok, []}
  end
end
