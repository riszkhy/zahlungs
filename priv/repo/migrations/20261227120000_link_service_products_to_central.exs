defmodule Zahlungs.Repo.Migrations.LinkServiceProductsToCentral do
  use Ecto.Migration

  # Data only. `Release.preview_service_products` shows beforehand what this
  # does; both ask the same module, so the list is what happens.
  alias Zahlungs.Services.ProductLinks

  def up, do: {:ok, _} = ProductLinks.link_all()
  def down, do: {:ok, _} = ProductLinks.unlink_all()
end
