defmodule Zahlungs.TableOrders.Item do
  @moduledoc "A line of a table order: the product, its name then, how many, its options and a note."
  use Ecto.Schema

  schema "table_order_items" do
    field :name, :string
    field :quantity, :integer
    field :note, :string

    belongs_to :table_order, Zahlungs.TableOrders.Order
    belongs_to :product, Zahlungs.Catalog.Product
    has_many :options, Zahlungs.TableOrders.ItemOption, foreign_key: :table_order_item_id
  end
end
