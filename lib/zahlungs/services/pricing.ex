defmodule Zahlungs.Services.Pricing do
  @moduledoc """
  The arithmetic of a service's price, shared by an organization's products
  (`Zahlungs.Services`) and the platform operator's (`Zahlungs.CentralServices`).
  """

  import Ecto.Changeset,
    only: [add_error: 3, get_field: 2, validate_change: 3, validate_number: 3]

  @doc "The margin on `base`: `value` percent of it, rounded up to the rupiah, or `value` rupiah."
  def margin("percent", percent, base) do
    base |> Decimal.mult(percent) |> Decimal.div(100) |> Decimal.round(0, :ceiling)
  end

  def margin(_amount, value, _base), do: value

  @max_amount 1_000_000_000

  @doc "Checks a margin field: not negative, at most 100% or Rp 1.000.000.000, two decimals."
  def validate_margin(changeset, field, kind) do
    {max, message} =
      if kind == "percent",
        do: {100, "paling banyak 100%"},
        else: {@max_amount, "terlalu besar"}

    changeset
    |> validate_number(field, greater_than_or_equal_to: 0, message: "tidak boleh negatif")
    |> validate_change(field, fn ^field, value ->
      # The column keeps two decimals and would round the rest unnoticed.
      if Decimal.equal?(Decimal.round(value, 2), value),
        do: [],
        else: [{field, "paling banyak 2 angka di belakang koma"}]
    end)
    |> at_most(field, max, message)
  end

  # On the field, not the change: Rp 500 is too much once the kind is percent.
  defp at_most(changeset, field, max, message) do
    value = get_field(changeset, field)

    if value && Decimal.gt?(value, max),
      do: add_error(changeset, field, message),
      else: changeset
  end

  @doc "Refuses a field sent blank, which would be cast to its default, 0."
  def require_typed(changeset, field, attrs) do
    value = attrs[to_string(field)]

    if is_binary(value) and String.trim(value) == "",
      do: add_error(changeset, field, "wajib diisi"),
      else: changeset
  end

  @doc "`price` up to a multiple of `step` rupiah (0: as it is); one already on it stays."
  def round_up(price, step) when is_integer(step) and step > 0 do
    price |> Decimal.div(step) |> Decimal.round(0, :ceiling) |> Decimal.mult(step)
  end

  def round_up(price, _step), do: price
end
