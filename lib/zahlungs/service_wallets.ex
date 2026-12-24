defmodule Zahlungs.ServiceWallets do
  @moduledoc """
  The prepaid balance each organization keeps with the platform operator for
  services (spec `docs/superpowers/specs/2026-12-22-saldo-usaha-design.md`).
  The operator tops it up and corrects it; the organization's admin reads it.
  A central service cuts its harga usaha from it, and gives it back when it
  fails (`follow/2`).

  The balance is stored and every change of it is an entry. Both are written
  by `record/2` alone, under a lock on the wallet, so they always agree.

  Writers and the lists across organizations are the platform operator's, by
  the role in the database. `balance/1`, `list_entries/2` and
  `count_entries/1` check no role: the caller gives an organization it may
  read (an admin's page: the one of its own scope).
  """
  import Ecto.Query

  alias Zahlungs.Accounts
  alias Zahlungs.Accounts.User
  alias Zahlungs.Organizations.Organization
  alias Zahlungs.Repo
  alias Zahlungs.Services.Transaction
  alias Zahlungs.ServiceWallets.{Entry, Wallet}

  @max_id 9_223_372_036_854_775_807

  ## Reading

  @doc "The organization's balance; 0 before its first entry."
  def balance(organization_id) do
    Repo.one(
      from(w in Wallet, where: w.organization_id == ^organization_id, select: w.balance),
      skip_org_id: true
    ) || Decimal.new(0)
  end

  @doc """
  The organization's entries, newest first, with who recorded them.
  Options: `:limit` (default 25) and `:offset`.
  """
  def list_entries(organization_id, opts \\ []) do
    Repo.all(
      from(e in Entry,
        where: e.organization_id == ^organization_id,
        left_join: u in assoc(e, :recorded_by),
        preload: [recorded_by: u],
        order_by: [desc: e.id],
        limit: ^Keyword.get(opts, :limit, 25),
        offset: ^Keyword.get(opts, :offset, 0)
      ),
      skip_org_id: true
    )
  end

  @doc "How many entries the organization has."
  def count_entries(organization_id) do
    Repo.aggregate(
      from(e in Entry, where: e.organization_id == ^organization_id),
      :count,
      skip_org_id: true
    )
  end

  @doc """
  For the platform operator: `{:ok, [%{organization: org, balance: decimal,
  level: level}]}` by name, the active organizations and any other that has
  entries. Options: `:search` is part of the name; `:low_only` leaves those with
  a `level/2`, the smallest balance first.
  """
  def list_wallets(%User{} = operator, opts \\ []) do
    with :ok <- check_operator(operator) do
      wallets =
        from [o, w] in with_wallets(),
          where: o.status == "active" or not is_nil(w.id),
          where: like(o.name, ^like_pattern(opts[:search])),
          select: %{organization: o, balance: coalesce(w.balance, 0)}

      query =
        if opts[:low_only],
          do: from([o, w] in low(wallets), order_by: [coalesce(w.balance, 0), o.name, o.id]),
          else: from(o in wallets, order_by: [o.name, o.id])

      {:ok,
       query |> Repo.all() |> Enum.map(&Map.put(&1, :level, level(&1.organization, &1.balance)))}
    end
  end

  @doc "For the platform operator: `{:ok, n}` organizations with a `level/2`."
  def count_low(%User{} = operator) do
    with :ok <- check_operator(operator),
         do: {:ok, Repo.aggregate(low(with_wallets()), :count)}
  end

  @doc """
  For the platform operator: `{:ok, decimal}`, what organizations selling
  central services now can still spend. One that owes doesn't lessen it.
  """
  def spendable(%User{} = operator) do
    with :ok <- check_operator(operator) do
      total =
        Repo.one(
          from [o, w] in with_wallets(),
            where: o.status == "active" and o.service_source == "central",
            where: w.balance > 0,
            select: sum(w.balance)
        )

      {:ok, total || Decimal.new(0)}
    end
  end

  defp with_wallets do
    from o in Organization, left_join: w in Wallet, on: w.organization_id == o.id
  end

  # `level/2` in SQL: those that have one.
  defp low(query) do
    from [o, w] in query,
      where: o.status == "active" and o.service_source == "central",
      where: coalesce(w.balance, 0) <= 0 or w.balance < o.low_balance_limit
  end

  @doc """
  How urgent an organization's balance is: `:empty` (nothing left, or owing),
  `:low` (below its limit) or nil. Only an active organization that sells
  central services has one: nobody else is cut, or can be topped up.
  """
  def level(%Organization{status: "active", service_source: "central"} = organization, balance) do
    cond do
      not Decimal.positive?(balance) -> :empty
      Decimal.lt?(balance, organization.low_balance_limit) -> :low
      true -> nil
    end
  end

  def level(%Organization{}, _balance), do: nil

  @doc """
  What an organization's own pages say of its balance: `%{level: level/2,
  balance: decimal, limit: decimal, central?: boolean}`. Like `balance/1` it
  checks no role.
  """
  def warning(organization_id) do
    organization = Repo.get!(Organization, organization_id)
    balance = balance(organization_id)

    %{
      level: level(organization, balance),
      balance: balance,
      limit: organization.low_balance_limit,
      central?: organization.service_source == "central"
    }
  end

  @doc """
  The balance below which an admin's own organization is warned: whole rupiah
  from 0 to 1.000.000.000. `{:ok, organization}`, `{:error, :not_admin}` or a
  changeset.
  """
  def set_low_limit(%User{id: id}, amount) do
    admin = from u in User, where: u.id == ^id and u.role == "admin"

    with %User{organization_id: organization_id} <- Repo.one(admin, skip_org_id: true),
         {:ok, organization} <-
           Organization
           |> Repo.get!(organization_id)
           |> Organization.low_balance_limit_changeset(%{low_balance_limit: amount})
           |> Repo.update() do
      announce_change(organization_id)
      {:ok, organization}
    else
      nil -> {:error, :not_admin}
      {:error, changeset} -> {:error, changeset}
    end
  end

  # `%` and `_` in the search are text.
  defp like_pattern(search) do
    text = (search || "") |> String.trim() |> String.replace(~r/[\\%_]/, "\\\\\\0")
    "%" <> text <> "%"
  end

  @doc "An organization, for the platform operator; `id` as an integer or its text."
  def get_organization(%User{} = operator, id) do
    with :ok <- check_operator(operator),
         {:ok, id} <- parse_id(id),
         %Organization{} = organization <- Repo.get(Organization, id) do
      {:ok, organization}
    else
      {:error, reason} -> {:error, reason}
      nil -> {:error, :not_found}
    end
  end

  defp parse_id(id) when is_integer(id) and id > 0 and id <= @max_id, do: {:ok, id}

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {n, ""} -> parse_id(n)
      _ -> {:error, :not_found}
    end
  end

  defp parse_id(_id), do: {:error, :not_found}

  ## Writing

  @doc """
  Adds to an active organization's balance: `"amount"` (whole rupiah, from 1)
  and an optional `"note"`. Returns `{:ok, entry}` or `{:error, reason}`:
  `:not_platform_admin`, `:not_found`, `:not_active` or a changeset.
  """
  def top_up(%User{} = operator, organization_id, attrs),
    do: write(operator, organization_id, "topup", attrs)

  @doc """
  Corrects an organization's balance, whatever its status: a signed
  `"amount"` and the reason in `"note"`. The balance may go below zero: the
  organization then owes the operator. Returns as `top_up/3`, never
  `:not_active`.
  """
  def correct(%User{} = operator, organization_id, attrs),
    do: write(operator, organization_id, "correction", attrs)

  @doc "The checked changeset of a `\"topup\"` or `\"correction\"`, before it is recorded."
  def change_entry(kind, attrs), do: Entry.changeset(kind, attrs)

  defp write(operator, organization_id, kind, attrs) do
    with {:ok, organization} <- get_organization(operator, organization_id),
         {:ok, entry} <-
           Repo.retry_transaction(fn ->
             record_checked(organization.id, entry(operator, organization, kind, attrs))
           end) do
      announce_change(organization.id)
      {:ok, entry}
    end
  end

  @doc """
  `top_up/3` inside the caller's own transaction: returns the entry, or rolls
  that transaction back with the reason. The caller calls `announce_change/1`
  after its commit.
  """
  def add_topup(%User{} = operator, organization_id, attrs) do
    case get_organization(operator, organization_id) do
      {:ok, organization} ->
        record_checked(organization.id, entry(operator, organization, "topup", attrs))

      {:error, reason} ->
        Repo.rollback(reason)
    end
  end

  defp entry(operator, organization, kind, attrs) do
    kind
    |> Entry.changeset(attrs)
    |> Ecto.Changeset.change(organization_id: organization.id, recorded_by_id: operator.id)
  end

  defp record_checked(organization_id, changeset) do
    if Ecto.Changeset.get_field(changeset, :kind) == "topup" and not active?(organization_id),
      do: Repo.rollback(:not_active)

    record(organization_id, changeset)
  end

  defp active?(organization_id) do
    Repo.exists?(from o in Organization, where: o.id == ^organization_id and o.status == "active")
  end

  @doc """
  Makes the balance follow a central service's status, inside the caller's
  transaction and with the service's row locked: its cost is off the balance
  while it is `processing` or `success`, and back on it once `failed`. What
  was already done (`wallet_charged`) isn't done again, so it may be called
  after any change. An own service does nothing.

  `{:ok, transaction}`, or `{:error, :insufficient_balance}` for a new service
  the balance can't pay; nothing is written then. A failure turned back into
  a success was served, so it is cut even below zero. The caller calls
  `announce_change/1` after its commit.
  """
  def follow(%Transaction{source: "central"} = service, organization_id) do
    case {service.status in ["processing", "success"], service.wallet_charged} do
      {true, false} -> charge(service, organization_id)
      {false, true} -> {:ok, move(service, organization_id, "service_return", service.cost)}
      _as_it_should_be -> {:ok, service}
    end
  end

  def follow(%Transaction{} = service, _organization_id), do: {:ok, service}

  defp charge(service, organization_id) do
    balance = lock_wallet(organization_id).balance

    if service.status == "processing" and Decimal.lt?(balance, service.cost),
      do: {:error, :insufficient_balance},
      else: {:ok, move(service, organization_id, "service", Decimal.negate(service.cost))}
  end

  defp move(service, organization_id, kind, amount) do
    entry =
      Ecto.Changeset.change(%Entry{},
        organization_id: organization_id,
        kind: kind,
        amount: amount,
        note: "#{service.code} · #{service.product_name}",
        service_transaction_id: service.id
      )

    record(organization_id, entry)
    service |> Ecto.Changeset.change(wallet_charged: kind == "service") |> Repo.update!()
  end

  # The one place that changes a balance. Runs inside a transaction.
  defp record(_organization_id, %Ecto.Changeset{valid?: false} = changeset),
    do: Repo.rollback(%{changeset | action: :insert})

  defp record(organization_id, changeset) do
    wallet = lock_wallet(organization_id)
    balance = Decimal.add(wallet.balance, Ecto.Changeset.get_field(changeset, :amount))

    entry = changeset |> Ecto.Changeset.change(balance_after: balance) |> Repo.insert!()
    wallet |> Ecto.Changeset.change(balance: balance) |> Repo.update!()
    entry
  end

  defp lock_wallet(organization_id) do
    Repo.insert!(%Wallet{organization_id: organization_id}, on_conflict: :nothing)

    Repo.one!(
      from(w in Wallet, where: w.organization_id == ^organization_id, lock: "FOR UPDATE"),
      skip_org_id: true
    )
  end

  defp check_operator(user) do
    if Accounts.platform_admin?(user), do: :ok, else: {:error, :not_platform_admin}
  end

  ## Announcing changes

  @doc """
  Subscribes the calling process to `{:service_wallet_changed,
  organization_id}`, sent after each change of the organization's balance.
  """
  def subscribe(organization_id),
    do: Phoenix.PubSub.subscribe(Zahlungs.PubSub, topic(organization_id))

  @doc "Undoes `subscribe/1`."
  def unsubscribe(organization_id),
    do: Phoenix.PubSub.unsubscribe(Zahlungs.PubSub, topic(organization_id))

  @doc "Tells subscribers that the organization's balance changed, after the commit."
  def announce_change(organization_id) do
    message = {:service_wallet_changed, organization_id}
    Phoenix.PubSub.broadcast(Zahlungs.PubSub, topic(organization_id), message)
  end

  defp topic(organization_id), do: "service_wallet:#{organization_id}"
end
