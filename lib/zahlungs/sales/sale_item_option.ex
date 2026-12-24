defmodule Zahlungs.Sales.SaleItemOption do
  @moduledoc """
  An option chosen with a sold menu item, copied as it was: the line's
  `unit_price` and `purchase_price` already include its price and cost.
  """
  use Ecto.Schema

  schema "sale_item_options" do
    # The option it was; that one may be gone by now.
    field :option_id, :integer
    field :group_name, :string
    field :name, :string
    field :price, :decimal
    field :cost, :decimal

    belongs_to :sale_item, Zahlungs.Sales.SaleItem
  end
end
