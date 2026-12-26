defmodule Zahlungs.TableOrders.Order do
  @moduledoc """
  An order a customer sent from a table's QR code. `new` → `taken` (in a
  cashier's cart) → `paid` (a sale), or `rejected` / `cancelled`. Prices are
  not kept: the sale prices it when paid.
  """
  use Ecto.Schema

  schema "table_orders" do
    field :table_number, :integer
    field :customer_name, :string
    field :status, :string, default: "new"
    field :cancel_reason, :string

    belongs_to :store, Zahlungs.Stores.Store
    belongs_to :dining_table, Zahlungs.Tables.Table
    belongs_to :taken_by, Zahlungs.Accounts.User
    belongs_to :taken_shift, Zahlungs.Shifts.Shift
    belongs_to :sale, Zahlungs.Sales.Sale
    has_many :items, Zahlungs.TableOrders.Item, foreign_key: :table_order_id

    timestamps()
  end
end
