defmodule ZahlungsWeb.TableQr do
  @moduledoc "The link and QR code a table's customers scan to order."

  @doc "The table's order page, e.g. `https://kedai.example/m/<token>`."
  def url(token), do: ZahlungsWeb.Endpoint.url() <> "/m/" <> token

  @doc "The table's QR code as an inline SVG (no XML declaration)."
  def svg(token) do
    token
    |> url()
    |> EQRCode.encode()
    |> EQRCode.svg(width: 240)
    |> String.replace(~r/^<\?xml[^>]*>\s*/, "")
  end
end
