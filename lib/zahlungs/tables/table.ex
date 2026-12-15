defmodule Zahlungs.Tables.Table do
  @moduledoc """
  A table of a coffee-shop store. Its QR code carries `token`, never the
  number, so a customer can't order for another table by changing a digit.
  Hidden tables (`active: false`) keep their token, so a printed code works
  again when the count is raised back.
  """
  use Ecto.Schema

  schema "dining_tables" do
    field :number, :integer
    field :token, :string
    field :active, :boolean, default: true

    belongs_to :store, Zahlungs.Stores.Store

    timestamps()
  end
end
