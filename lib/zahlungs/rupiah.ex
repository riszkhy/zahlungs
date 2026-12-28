defmodule Zahlungs.Rupiah do
  @moduledoc "Rupiah in the texts the business layer writes itself."

  @doc ~S'"Rp 430.000": whole rupiah, dots between thousands.'
  def format(amount) do
    digits = amount |> Decimal.round(0) |> Decimal.abs() |> Decimal.to_string(:normal)

    grouped =
      digits |> String.reverse() |> String.replace(~r/(\d{3})(?=\d)/, "\\1.") |> String.reverse()

    if Decimal.negative?(amount), do: "-Rp #{grouped}", else: "Rp #{grouped}"
  end
end
