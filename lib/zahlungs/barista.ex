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
  alias Zahlungs.{LocalTime, Repo}
  alias Zahlungs.Sales.Sale
  alias Zahlungs.Stores.Store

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
end
