defmodule Zahlungs.Barista.Order do
  @moduledoc """
  A paid sale with menu items, in its store's queue: `waiting` → `done`.
  `number` counts from 1 on each `day` of the store. What to make is read from
  the sale.
  """
  use Ecto.Schema

  schema "barista_orders" do
    field :number, :integer
    field :day, :date
    field :status, :string, default: "waiting"
    field :done_at, :naive_datetime

    belongs_to :store, Zahlungs.Stores.Store
    belongs_to :sale, Zahlungs.Sales.Sale
    belongs_to :done_by, Zahlungs.Accounts.User

    timestamps()
  end
end
