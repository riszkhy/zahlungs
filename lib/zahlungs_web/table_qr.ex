defmodule ZahlungsWeb.TableQr do
  @moduledoc """
  The link and QR code a table's customers scan to order, and those of the
  other public pages (`link/1`, `qr/1`).
  """

  @doc "The table's order page, e.g. `https://kedai.example/m/<token>`."
  def url(token), do: link("/m/" <> token)

  @doc "The public address of `path`, by the rules of `url_for/2`."
  def link(path), do: address(ZahlungsWeb.Endpoint.struct_url(), path)

  @doc """
  The order page under `base`. A domain gets no port: it is reached through a
  proxy on 80/443, not on the app's own `PORT`. `localhost` and IP addresses
  (a shop's LAN) keep theirs.
  """
  def url_for(%URI{} = base, token), do: address(base, "/m/" <> token)

  defp address(base, path) do
    port = if domain?(base.host), do: nil, else: base.port

    %URI{scheme: base.scheme, host: base.host, port: port, path: path}
    |> URI.to_string()
  end

  defp domain?("localhost"), do: false

  defp domain?(host) when is_binary(host),
    do: match?({:error, _}, :inet.parse_address(String.to_charlist(host)))

  defp domain?(_host), do: false

  @doc "The table's QR code as an inline SVG."
  def svg(token), do: token |> url() |> qr()

  @doc "The QR code of an address as an inline SVG (no XML declaration)."
  def qr(address) do
    address
    |> EQRCode.encode()
    |> EQRCode.svg(width: 240)
    |> String.replace(~r/^<\?xml[^>]*>\s*/, "")
  end
end
