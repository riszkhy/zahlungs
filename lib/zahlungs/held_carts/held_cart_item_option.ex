defmodule Zahlungs.HeldCarts.HeldCartItemOption do
  @moduledoc """
  An option chosen on a held line. Resuming reads its price again; its name is
  kept so the cashier can be told when it is gone.
  """
  use Ecto.Schema

  schema "held_cart_item_options" do
    field :option_id, :integer
    field :group_name, :string
    field :name, :string

    belongs_to :held_cart_item, Zahlungs.HeldCarts.HeldCartItem
  end
end
