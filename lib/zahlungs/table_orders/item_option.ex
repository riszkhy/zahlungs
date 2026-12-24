defmodule Zahlungs.TableOrders.ItemOption do
  @moduledoc """
  An option a customer chose on a line of a table order. Taking the order reads
  it again; its name is kept for the cashier's list and to say when it is gone.
  """
  use Ecto.Schema

  schema "table_order_item_options" do
    field :option_id, :integer
    field :name, :string

    belongs_to :table_order_item, Zahlungs.TableOrders.Item
  end
end
