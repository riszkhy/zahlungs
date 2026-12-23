defmodule Zahlungs.Services.Pricing do
  @moduledoc """
  The arithmetic of a service's price, shared by an organization's products
  (`Zahlungs.Services`) and the platform operator's (`Zahlungs.CentralServices`).
  """

  @doc "The margin on `base`: `value` percent of it, rounded up to the rupiah, or `value` rupiah."
  def margin("percent", percent, base) do
    base |> Decimal.mult(percent) |> Decimal.div(100) |> Decimal.round(0, :ceiling)
  end

  def margin(_amount, value, _base), do: value

  @doc "`price` up to a multiple of `step` rupiah (0: as it is); one already on it stays."
  def round_up(price, step) when is_integer(step) and step > 0 do
    price |> Decimal.div(step) |> Decimal.round(0, :ceiling) |> Decimal.mult(step)
  end

  def round_up(price, _step), do: price
end
