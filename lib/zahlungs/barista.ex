defmodule Zahlungs.Barista do
  @moduledoc """
  What a coffee store's barista has to make (spec
  `docs/superpowers/specs/2026-12-26-layar-barista-design.md`): every sale with
  a menu item joins its store's queue in its own transaction
  (`Zahlungs.Sales.create_sale/3`). Changes are broadcast on
  `"barista:store:<id>"`.
  """
  import Ecto.Query, warn: false

  alias Zahlungs.Barista.Order
  alias Zahlungs.{LocalTime, Repo, Scope, Stores}
  alias Zahlungs.Sales.{Sale, SaleItem}
  alias Zahlungs.Stores.Store

  # An order nobody finished leaves by itself.
  @kept_seconds 12 * 60 * 60
  @last_done 10
  @max_id 9_223_372_036_854_775_807

  @doc """
  Does the menu have the barista screen: for a coffee store's cashier, and for
  an admin whose organization has a coffee store.
  """
  def offered?(%Scope{user: %{role: "admin"}}), do: Stores.any_coffee?()

  def offered?(%Scope{user: %{role: "cashier"}, store: %Store{} = store}),
    do: Stores.business_type(store) == "coffee"

  def offered?(_scope), do: false

  @doc "Listens for changes to a store's queue: `{:barista_changed, store_id}`."
  def subscribe(store_id), do: Phoenix.PubSub.subscribe(Zahlungs.PubSub, topic(store_id))

  @doc "Tells the store's screens its queue changed."
  def changed(store_id) do
    Phoenix.PubSub.broadcast(Zahlungs.PubSub, topic(store_id), {:barista_changed, store_id})
  end

  defp topic(store_id), do: "barista:store:#{store_id}"

  @doc """
  Inside the sale's transaction, as its last step: the sale joins the queue with
  the store's next number of that day. The counter's row stays locked until the
  transaction ends, and one changed meanwhile raises: run the whole in
  `Zahlungs.Repo.retry_transaction/1`.
  """
  def enqueue(%Sale{} = sale, %Store{} = store, today \\ nil) do
    today = today || LocalTime.today(store)

    Repo.insert(%Order{
      store_id: store.id,
      sale_id: sale.id,
      number: next_number(store.id, today),
      day: today
    })
  end

  # One statement, so two sales can't read the same number. MariaDB assigns from
  # left to right: `last` still sees the old `day`.
  defp next_number(store_id, today) do
    Repo.query!(
      """
      INSERT INTO barista_counters (store_id, day, last) VALUES (?, ?, 1)
      ON DUPLICATE KEY UPDATE last = IF(day = VALUES(day), last + 1, 1), day = VALUES(day)
      """,
      [store_id, today]
    )

    Repo.one!(from c in "barista_counters", where: c.store_id == ^store_id, select: c.last)
  end

  @doc """
  The orders paid in the scope's store in the last 12 hours: `waiting`, oldest
  first (also those cancelled since, see `cancelled?/1`), and the last ten
  `done`, latest first. Each with its sale and the sale's menu items.
  """
  def list(%Scope{} = scope, now \\ NaiveDateTime.utc_now()) do
    recent =
      from o in Order,
        join: s in assoc(o, :sale),
        as: :sale,
        where: o.store_id == ^Scope.store_id(scope),
        where: o.inserted_at > ^NaiveDateTime.add(now, -@kept_seconds)

    waiting = from o in recent, where: o.status == "waiting", order_by: [o.inserted_at, o.id]

    done =
      from [o, sale: s] in recent,
        where: o.status == "done" and s.status == "completed",
        order_by: [desc: o.done_at, desc: o.id],
        limit: @last_done

    menu =
      from i in SaleItem,
        where: not i.stocked,
        order_by: i.id,
        preload: [:product, :options]

    [waiting: waiting, done: done]
    |> Map.new(fn {key, query} ->
      {key, query |> Repo.all() |> Repo.preload(sale: [items: menu])}
    end)
  end

  @doc "Was the order's sale voided or returned? (Loaded by `list/2`.)"
  def cancelled?(%Order{sale: %Sale{status: status}}), do: status != "completed"

  @doc """
  Made, or a cancelled one put away. Nothing happens to an order that is done
  already or isn't of the scope's store: another tablet was first.
  """
  def finish(%Scope{} = scope, id) do
    set = [status: "done", done_at: now(), done_by_id: scope.user.id]
    change(scope, id, dynamic([o], o.status == "waiting"), set)
  end

  @doc "Back to its place among the waiting, unless its sale was taken back."
  def undo(%Scope{} = scope, id) do
    completed = from s in Sale, where: s.status == "completed", select: s.id
    where = dynamic([o], o.status == "done" and o.sale_id in subquery(completed))
    change(scope, id, where, status: "waiting", done_at: nil, done_by_id: nil)
  end

  defp change(scope, id, where, set) do
    store_id = Scope.store_id(scope)

    with id when is_integer(id) <- order_id(id),
         mine = from(o in Order, where: o.id == ^id and o.store_id == ^store_id, where: ^where),
         {1, _} <- Repo.update_all(mine, set: [updated_at: now()] ++ set) do
      changed(store_id)
    end

    :ok
  end

  defp order_id(id) when is_integer(id) and id in 1..@max_id, do: id

  defp order_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {id, ""} when id in 1..@max_id -> id
      _ -> nil
    end
  end

  defp order_id(_id), do: nil

  defp now, do: NaiveDateTime.utc_now(:second)
end
