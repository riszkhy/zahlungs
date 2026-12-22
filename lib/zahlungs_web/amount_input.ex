defmodule ZahlungsWeb.AmountInput do
  @moduledoc """
  Reads a rupiah amount as people type it: dots between thousands and a comma
  before the cents ("245.000" or "245.000,00"). Dropping every non-digit
  instead would read "245.000,00" as 24.500.000.
  """

  alias ZahlungsWeb.CoreComponents

  @doc """
  The amount as a plain decimal string for the contexts: "245.000,50" →
  "245000.50", "Rp 12.000" → "12000", "" → "".
  """
  def parse(value) when is_binary(value) do
    case value |> String.replace(~r/[^\d,]/, "") |> String.split(",") do
      [whole] ->
        whole

      [whole, cents | _] ->
        if cents == "", do: whole, else: whole <> "." <> String.slice(cents, 0, 2)
    end
  end

  def parse(_value), do: ""

  @doc """
  `parse/1` for a field whose sign matters: a minus is kept, so validation
  refuses "-5.000" instead of it turning into 5000. Only for what a form sends;
  an already plain "1500.5" would lose its point.
  """
  def typed(value) do
    amount = parse(value)
    if amount != "" and value =~ ~r/^\D*-/, do: "-" <> amount, else: amount
  end

  @doc """
  `typed/1` for an amount that can't be put right later: `{:ok, plain}` only
  for digits with dots just between thousands and at most two digits after a
  comma (or blank), else `{:error, message}`. A pasted "1500000.00" or
  "1,500,000" would otherwise be read as another amount.
  """
  def strict(value) do
    amount = value |> to_string() |> String.replace(~r/^\s*Rp|\s/i, "")

    cond do
      String.starts_with?(typed(amount), "-") ->
        {:error, "isi tanpa tanda minus"}

      amount == "" or amount =~ ~r/^(\d+|\d{1,3}(\.\d{3})+)(,\d{0,2})?$/ ->
        {:ok, parse(amount)}

      true ->
        {:error, "tulis seperti 1.500.000"}
    end
  end

  @doc """
  `typed/1` for a field that holds a percent or rupiah, by the kind picked next
  to it. A percent's dot or comma is its decimal point ("2.5" or "2,5").
  """
  def typed(value, "percent") when is_binary(value),
    do: value |> String.trim() |> String.replace(",", ".")

  def typed(value, _kind), do: typed(value)

  @doc "`typed/1` on these keys of a form's params, where they were sent."
  def typed_params(params, keys) do
    Enum.reduce(keys, params, fn key, params ->
      if is_map_key(params, key), do: Map.update!(params, key, &typed/1), else: params
    end)
  end

  @doc """
  The way back, for the field: a plain amount ("150000", a Decimal) →
  "150.000", "1500.5" → "1.500,50". Blank stays blank.
  """
  def show(value) when value in [nil, ""], do: ""

  def show(value),
    do: value |> CoreComponents.format_price() |> String.replace("Rp ", "")

  @doc """
  `show/1` without cents, for a field with the MoneyInput hook: the hook keeps
  digits only and would read ",50" as two more digits.
  """
  def show_whole(value) when value in [nil, ""], do: ""
  def show_whole(value), do: value |> Decimal.new() |> Decimal.round(0, :down) |> show()

  @doc "`show/1` for a percent-or-rupiah field: a percent as \"2,5\"."
  def show(value, "percent") when value not in [nil, ""] do
    case Decimal.parse(to_string(value)) do
      {percent, ""} ->
        percent |> Decimal.normalize() |> Decimal.to_string(:normal) |> String.replace(".", ",")

      _ ->
        to_string(value)
    end
  end

  def show(value, _kind), do: show(value)
end
