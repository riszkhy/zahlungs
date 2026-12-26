defmodule Zahlungs.Tables do
  @moduledoc """
  The tables of a coffee-shop store and their QR codes (spec
  `docs/superpowers/specs/2026-12-16-pesan-meja-design.md`). An admin sets how
  many tables a store has; tables 1..n are active, higher ones hidden, never
  deleted. A table is found by its token from the public order page, across
  organizations.
  """
  import Ecto.Query

  alias Zahlungs.Accounts.User
  alias Zahlungs.Repo
  alias Zahlungs.Scope
  alias Zahlungs.Stores
  alias Zahlungs.Stores.Store
  alias Zahlungs.Tables.Table

  @max_count 200

  @doc "The active tables of a store, by number."
  def list(%Store{id: store_id}) do
    Repo.all(
      from t in Table,
        where: t.store_id == ^store_id and t.active,
        order_by: t.number
    )
  end

  @doc """
  Sets a coffee store's table count (0..#{@max_count}) and brings its tables in
  line, in one transaction: missing numbers are made, 1..n are active, the rest
  hidden.
  """
  def set_count(%User{} = admin, %Store{} = store, count) do
    with {:ok, n} <- parse_count(count) do
      as_admin(admin, fn -> save_count_in_transaction(store, n) end)
    end
  end

  defp save_count_in_transaction(store, n), do: Repo.transaction(fn -> save_count(store, n) end)

  defp save_count(store, n) do
    locked = Repo.one!(from s in Store, where: s.id == ^store.id, lock: "FOR UPDATE")

    if Stores.business_type(locked) != "coffee", do: Repo.rollback(:not_coffee)

    updated = locked |> Ecto.Changeset.change(table_count: n) |> Repo.update!()
    sync_tables(locked.id, n)
    updated
  end

  defp parse_count(n) when is_integer(n) and n >= 0 and n <= @max_count, do: {:ok, n}

  defp parse_count(text) when is_binary(text) do
    case Integer.parse(String.trim(text)) do
      {n, ""} -> parse_count(n)
      _ -> {:error, :invalid_count}
    end
  end

  defp parse_count(_), do: {:error, :invalid_count}

  defp sync_tables(store_id, n) do
    existing = Repo.all(from t in Table, where: t.store_id == ^store_id, select: t.number)
    now = NaiveDateTime.utc_now(:second)

    rows =
      for number <- 1..n//1, number not in existing do
        %{
          store_id: store_id,
          number: number,
          token: new_token(),
          active: true,
          inserted_at: now,
          updated_at: now
        }
      end

    if rows != [], do: Repo.insert_all(Table, rows)

    Repo.update_all(
      from(t in Table, where: t.store_id == ^store_id and t.number <= ^n and not t.active),
      set: [active: true, updated_at: now]
    )

    Repo.update_all(
      from(t in Table, where: t.store_id == ^store_id and t.number > ^n and t.active),
      set: [active: false, updated_at: now]
    )
  end

  @doc """
  The active coffee stores of the scope (its store, or the organization's on
  all stores) that have no tables and weren't skipped, by name: Home suggests
  setting them up. One query.
  """
  def needing_setup(%Scope{store: store}) do
    query =
      from s in Store,
        join: o in assoc(s, :organization),
        where:
          s.active and s.table_count == 0 and not s.table_setup_skipped and
            coalesce(s.business_type, o.business_type) == "coffee",
        order_by: s.name

    query = if store, do: where(query, [s], s.id == ^store.id), else: query
    Repo.all(query)
  end

  @doc """
  Marks a store of the admin's organization as taking no table orders, so Home
  stops suggesting its tables. The role is read from the database.
  """
  def skip_setup(%User{} = admin, store_id) do
    as_admin(admin, fn ->
      with {:ok, id} <- parse_id(store_id),
           %Store{} = store <- Repo.get(Store, id) do
        store |> Ecto.Changeset.change(table_setup_skipped: true) |> Repo.update()
      else
        _ -> {:error, :not_found}
      end
    end)
  end

  defp parse_id(id) when is_integer(id), do: {:ok, id}

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {n, ""} -> {:ok, n}
      _ -> :error
    end
  end

  defp parse_id(_), do: :error

  @doc "A new token for the table: its old QR code stops working."
  def regenerate(%User{} = admin, %Table{} = table) do
    as_admin(admin, fn ->
      table
      |> Ecto.Changeset.change(token: new_token())
      |> Repo.update()
    end)
  end

  @doc """
  The active table with this token and its store, when the store is active
  and a coffee shop. Crosses organizations: the caller is a customer.
  """
  def get_by_token(token) when is_binary(token) and token != "" do
    with %Table{active: true} = table <- Repo.get_by(Table, token: token),
         %Store{active: true} = store <- Repo.get(Store, table.store_id, skip_org_id: true),
         "coffee" <- in_org(store, fn -> Stores.business_type(store) end) do
      {:ok, %{table: table, store: store}}
    else
      _ -> {:error, :invalid}
    end
  end

  def get_by_token(_token), do: {:error, :invalid}

  defp new_token, do: :crypto.strong_rand_bytes(16) |> Base.url_encode64(padding: false)

  defp in_org(store, fun) do
    previous = Repo.get_org_id()
    Repo.put_org_id(store.organization_id)

    try do
      fun.()
    after
      Repo.put_org_id(previous)
    end
  end

  defp as_admin(user, fun) do
    Repo.put_org_id(user.organization_id)

    if Repo.exists?(from(u in User, where: u.id == ^user.id and u.role == "admin"),
         skip_org_id: true
       ),
       do: fun.(),
       else: {:error, :not_admin}
  end
end
