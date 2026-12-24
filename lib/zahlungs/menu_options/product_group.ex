defmodule Zahlungs.MenuOptions.ProductGroup do
  @moduledoc "An option group attached to a menu item."
  use Ecto.Schema

  schema "product_option_groups" do
    belongs_to :product, Zahlungs.Catalog.Product
    belongs_to :option_group, Zahlungs.MenuOptions.Group
  end
end
