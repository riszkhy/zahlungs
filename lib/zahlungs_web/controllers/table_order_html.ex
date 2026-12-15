defmodule ZahlungsWeb.TableOrderHTML do
  use ZahlungsWeb, :html

  embed_templates "table_order_html/*"

  @doc "The quantity typed for a product, kept after a refused order."
  def typed_quantity(typed, product_id), do: Map.get(typed["items"], "#{product_id}", "")
end
