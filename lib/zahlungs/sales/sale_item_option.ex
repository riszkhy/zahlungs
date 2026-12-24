defmodule Zahlungs.Sales.SaleItemOption do
  @moduledoc """
  An option chosen with a sold menu item, copied as it was: the line's
  `unit_price` and `purchase_price` already include its price and cost.
  """
  use Ecto.Schema

  schema "sale_item_options" do
    field :group_name, :string
    field :name, :string
    field :price, :decimal
    field :cost, :decimal

    belongs_to :sale_item, Zahlungs.Sales.SaleItem
    # nil once the option is deleted.
    belongs_to :option, Zahlungs.MenuOptions.Option
  end
end
