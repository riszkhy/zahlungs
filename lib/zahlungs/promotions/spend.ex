defmodule Zahlungs.Promotions.Spend do
  @moduledoc """
  What a minimum-spend promotion takes off a note ("spend Rp 100.000, get
  Rp 10.000 off"). The one rule, for the cashier screen and the sale alike.
  Pure: no database.

  The spend is what the lines cost after their own promotions
  (`Zahlungs.Promotions.Rule`), consignment goods left out. A note gets one such
  promotion: of those whose minimum it reaches, the one taking off the most, on a
  tie the oldest. Each line carries its share, by what it costs, so that what is
  reported per product is net of it.
  """

  alias Zahlungs.Promotions.Promotion

  @doc """
  Gives each line of a cart, as `Rule.apply/2` returns them, its share as
  `spend_discount`, and what the sale keeps: `%{spend_discount, promotion_id,
  promotion_name}` (0, nil, nil without such a promotion). The shares add up to
  the sale's, and none is more than its line costs.
  """
  def spend(lines, promotions) do
    nets = Enum.map(lines, &net/1)
    {off, promotion} = best(promotions, Enum.sum(nets))

    lines =
      Enum.zip_with(lines, shares(nets, off), fn line, share ->
        Map.put(line, :spend_discount, money(share))
      end)

    {lines,
     %{
       spend_discount: money(off),
       promotion_id: promotion && promotion.id,
       promotion_name: promotion && promotion.name
     }}
  end

  @doc """
  What to tell the cashier: `%{promotion_id, offer, missing, consignment?}`, how
  much is `missing` until the next promotion that takes off more than those
  reached would by then; nil without one, or before half of its minimum spend.
  `consignment?`: the cart has goods that don't count.
  """
  def spend_reminder(lines, promotions) do
    spend = lines |> Enum.map(&net/1) |> Enum.sum()

    case next(promotions, spend) do
      {promotion, min_spend} when 2 * spend >= min_spend ->
        %{
          promotion_id: promotion.id,
          offer: Promotion.offer(promotion),
          missing: money(min_spend - spend),
          consignment?: Enum.any?(lines, & &1.product.consignment)
        }

      _ ->
        nil
    end
  end

  # The nearest promotion worth spending more for, with its minimum spend.
  defp next(promotions, spend) do
    {reached, ahead} =
      promotions
      |> Enum.filter(&Promotion.spend?/1)
      |> Enum.split_with(&(cents(&1.min_spend) <= spend))

    ahead
    |> Enum.map(&cents(&1.min_spend))
    |> Enum.uniq()
    |> Enum.sort()
    |> Enum.find_value(fn min_spend ->
      {off, promotion} = best(promotions, min_spend)
      {off_anyway, _promotion} = best(reached, min_spend)

      if off > off_anyway and cents(promotion.min_spend) == min_spend,
        do: {promotion, min_spend}
    end)
  end

  # {discount, promotion} at that spend.
  defp best(promotions, spend) do
    for(
      promotion <- promotions,
      Promotion.spend?(promotion),
      cents(promotion.min_spend) <= spend,
      off = off(promotion, spend),
      off > 0,
      do: {off, promotion}
    )
    |> Enum.min_by(fn {off, promotion} -> {-off, promotion.id} end, fn -> {0, nil} end)
  end

  defp off(%Promotion{kind: "spend_amount", value: value}, spend), do: min(cents(value), spend)

  # Floored to the rupiah. Spend and percent both have two decimals.
  defp off(%Promotion{kind: "spend_percent", value: value, max_discount: most}, spend) do
    off = div(spend * cents(value), 1_000_000) * 100
    if most, do: min(off, cents(most)), else: off
  end

  # Whole rupiah, unless an amount has cents. What the division leaves goes one
  # by one to the lines that lost the most by it, so a share never gets above
  # what its line costs.
  defp shares(nets, 0), do: Enum.map(nets, fn _net -> 0 end)

  defp shares(nets, off) do
    unit = if Enum.all?([off | nets], &(rem(&1, 100) == 0)), do: 100, else: 1
    total = Enum.sum(nets)

    parts =
      for {net, place} <- Enum.with_index(nets) do
        part = div(net, unit) * off
        %{place: place, net: net, share: div(part, total), left: rem(part, total)}
      end

    over = div(off, unit) - (parts |> Enum.map(& &1.share) |> Enum.sum())

    rounded_up =
      parts
      |> Enum.sort_by(&{-&1.left, -&1.net, &1.place})
      |> Enum.take(over)
      |> MapSet.new(& &1.place)

    Enum.map(parts, &((&1.share + if(&1.place in rounded_up, do: 1, else: 0)) * unit))
  end

  defp net(%{product: %{consignment: true}}), do: 0
  defp net(line), do: cents(line.unit_price) * line.quantity - cents(line.discount)

  # Whole numbers, as in `Rule`.
  defp cents(amount), do: amount |> Decimal.mult(100) |> Decimal.round(0) |> Decimal.to_integer()
  defp money(cents), do: Decimal.new(1, cents, -2)
end
