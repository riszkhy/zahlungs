defmodule Zahlungs.QueueScreen do
  @moduledoc """
  Layar panggilan (spec `docs/superpowers/specs/2026-12-26-layar-panggilan-design.md`):
  the queue numbers of a coffee store that are being made and those ready, for
  its customers. Whoever has the store's link (`/q/<screen_token>`) sees them,
  without a login, so `board/2` gives nothing else of an order. The numbers
  follow what the barista does (`Zahlungs.Barista`), whose broadcasts tell a
  screen to look again.
  """
  import Ecto.Query, warn: false

  require Logger

  alias Zahlungs.{Accounts, Barista, Repo}
  alias Zahlungs.Accounts.User
  alias Zahlungs.Barista.Order
  alias Zahlungs.Stores
  alias Zahlungs.Stores.Store

  # Typed with a TV's remote, so short, and without characters that look alike.
  @alphabet ~c"abcdefghjkmnpqrstuvwxyz23456789"
  @token_length 10
  @token ~r/\A[a-hjkmnp-z2-9]{10}\z/

  @ready_seconds 10 * 60
  # As the barista screen: an order nobody finished leaves by itself.
  @kept_seconds 12 * 60 * 60
  @max_id 9_223_372_036_854_775_807

  @doc """
  Gives a coffee store of the admin's organization a new link. The one it had
  stops working, also on screens that are open. The role is read from the
  database. `{:ok, store}` or `{:error, :not_admin | :not_found | :not_coffee}`.
  """
  def new_link(%User{id: id}, store_id) do
    admin = Accounts.get_user!(id)

    if Accounts.admin?(admin) do
      Repo.put_org_id(admin.organization_id)
      replace_link(find_store(store_id))
    else
      {:error, :not_admin}
    end
  end

  defp replace_link(nil), do: {:error, :not_found}

  defp replace_link(store) do
    if Stores.business_type(store) == "coffee" do
      store = store |> Ecto.Changeset.change(screen_token: new_token()) |> Repo.update!()
      Barista.changed(store.id)
      {:ok, store}
    else
      {:error, :not_coffee}
    end
  end

  defp find_store(id) do
    case Integer.parse(to_string(id)) do
      {id, ""} when id in 1..@max_id -> Repo.get(Store, id)
      _ -> nil
    end
  end

  defp new_token do
    {token, _state} =
      Enum.map_reduce(1..@token_length, :crypto.rand_seed_s(), fn _, state ->
        {n, state} = :rand.uniform_s(length(@alphabet), state)
        {Enum.at(@alphabet, n - 1), state}
      end)

    List.to_string(token)
  end

  @doc """
  What the screen with this link shows now: `{:ok, store, board}`, or `:no_link`.
  `:unavailable` when the database can't answer: nobody stands beside a TV to
  reload a page that crashed, so the screen asks again later.
  """
  def look(token) do
    case get_store(token) do
      nil -> :no_link
      store -> {:ok, store, board(store)}
    end
  rescue
    error in [DBConnection.ConnectionError, MyXQL.Error] ->
      Logger.error("queue screen: " <> Exception.message(error))
      :unavailable
  end

  @doc """
  The store this link belongs to, or nil: it must be active and a coffee store.
  Crosses organizations, since a customer opens it, and leaves the process's
  own organization as it is.
  """
  def get_store(token) when is_binary(token) do
    token = token |> String.trim() |> String.downcase()

    if token =~ @token do
      Repo.one(
        from(s in Store,
          join: o in assoc(s, :organization),
          where: s.screen_token == ^token and s.active,
          where: coalesce(s.business_type, o.business_type) == "coffee"
        ),
        skip_org_id: true
      )
    end
  end

  def get_store(_token), do: nil

  @doc """
  The store's numbers of the last 12 hours, those of sales taken back left out:
  `making`, oldest first, and `ready`, those finished in the last ten minutes,
  latest first. Each `%{number, table, key}`: `table` is nil without one, and
  `key` tells yesterday's number 1 from today's.
  """
  def board(%Store{id: store_id}, now \\ NaiveDateTime.utc_now()) do
    recent =
      from o in Order,
        join: s in assoc(o, :sale),
        where: o.store_id == ^store_id and s.status == "completed",
        where: o.inserted_at > ^NaiveDateTime.add(now, -@kept_seconds),
        select: %{number: o.number, table: s.table_number, day: o.day}

    making = from o in recent, where: o.status == "waiting", order_by: [o.inserted_at, o.id]

    ready =
      from o in recent,
        where: o.status == "done" and o.done_at > ^NaiveDateTime.add(now, -@ready_seconds),
        order_by: [desc: o.done_at, desc: o.id]

    %{making: entries(making), ready: entries(ready)}
  end

  defp entries(query) do
    for %{number: number, table: table, day: day} <- Repo.all(query),
        do: %{number: number, table: table, key: "#{day}-#{number}"}
  end
end
