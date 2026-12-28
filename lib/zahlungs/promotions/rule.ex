defmodule Zahlungs.Promotions.Rule do
  @moduledoc """
  What promotions take off a cart. The one rule, for the cashier screen and the
  sale alike (`Zahlungs.Promotions.apply/2`). Pure: no database.

  A line gets at most one promotion, and consignment products none.

    * Its own discount: of the percent and rupiah promotions for its product or
      category, the one taking off the most.
    * "Buy X, get Y free" counts all its products in the cart together: units
      from the dearest down, in sets of X+Y, and in each full set the Y cheapest
      are free. What doesn't fill a set is paid.

  A line with a discount of its own joins a set only when that takes off more in
  all; on a tie it keeps its own. Of several "buy X, get Y" promotions the one
  that gains the most goes first (on a tie the oldest), the others get what it
  left.

  A minimum spend is for the whole note and comes after this: `Promotions.Spend`.

  The total doesn't depend on the order of the lines: the screen has them as
  they were added, the sale by product, and the sale refuses a total that isn't
  the screen's. So every choice here goes by what a line is, and by its place
  only between lines that are the same in all that counts.
  """
  # apply/2 below is this module's.
  import Kernel, except: [apply: 2]

  alias Zahlungs.Promotions.Promotion

  # A line without a promotion: {discount, promotion}.
  @none {Decimal.new(0), nil}

  @doc """
  Gives each line (`%{product: %{id, category_id, consignment}, quantity,
  unit_price}`) its `discount`, `promotion_id` and `promotion_name` (0, nil, nil
  without one), in the order given. A line that helped to fill a set carries the
  promotion also when it is paid in full (discount 0).
  """
  def apply(lines, promotions) do
    sets = Enum.filter(promotions, &(&1.kind == "buy_get"))
    own = own(promotions)

    entries =
      for {line, place} <- Enum.with_index(lines) do
        {discount, _promotion} = found = own_discount(line, own)

        %{line: line, place: place, price: cents(line.unit_price), own: cents(discount)}
        |> Map.put(:found, found)
      end

    claims = claim(entries, sets, %{})

    Enum.map(entries, fn entry ->
      {discount, promotion} = claims[entry.place] || entry.found

      Map.merge(entry.line, %{
        discount: discount,
        promotion_id: promotion && promotion.id,
        promotion_name: promotion && promotion.name
      })
    end)
  end

  @doc """
  The "buy X, get Y free" promotions of which only the free ones are missing in
  the cart: `%{promotion_id, offer, add, line}`, `add` being how many and `line`
  the one of `lines` to add them to, oldest promotion first. Only when it is
  true: with that many more of that line (which may give its `:stock`), the cart
  costs no more. A dearer line would.
  """
  def reminders(lines, promotions) do
    promotions
    |> Enum.filter(&(&1.kind == "buy_get"))
    |> Enum.sort_by(& &1.id)
    |> Enum.flat_map(fn promotion ->
      matching = lines |> Enum.with_index() |> Enum.filter(&for?(promotion, &1))
      missing = missing(matching, promotion)

      line = missing && free_to_add(lines, matching, missing, promotions)
      if line, do: [reminder(promotion, missing, line)], else: []
    end)
  end

  defp reminder(promotion, add, line),
    do: %{promotion_id: promotion.id, offer: Promotion.offer(promotion), add: add, line: line}

  defp for?(promotion, {line, _place}), do: matches?(promotion, line.product)

  # How many units fill the set that was begun, nil while some must still be paid.
  defp missing(matching, %{buy_quantity: buy, free_quantity: free}) do
    units = matching |> Enum.map(fn {line, _place} -> line.quantity end) |> Enum.sum()
    begun = rem(units, buy + free)
    if begun >= buy, do: buy + free - begun
  end

  # The line of which `add` more are free, or nil. Tried with the cheapest line
  # that has stock for it, and the cheapest of those without a discount of their
  # own.
  defp free_to_add(lines, matching, add, promotions) do
    own = own(promotions)

    with_stock =
      matching
      |> Enum.filter(fn {line, _place} -> (line[:stock] || :any) >= line.quantity + add end)
      |> Enum.sort_by(fn {line, _place} -> cents(line.unit_price) end)

    without_own = Enum.find(with_stock, fn {line, _place} -> own_discount(line, own) == @none end)
    now = total(lines, promotions)

    [List.first(with_stock), without_own]
    |> Enum.reject(&is_nil/1)
    |> Enum.uniq()
    |> Enum.find_value(fn {line, place} ->
      more = List.update_at(lines, place, &%{&1 | quantity: &1.quantity + add})
      if total(more, promotions) <= now, do: line
    end)
  end

  # What the cart costs, in cents.
  defp total(lines, promotions) do
    lines
    |> apply(promotions)
    |> Enum.map(&(cents(&1.unit_price) * &1.quantity - cents(&1.discount)))
    |> Enum.sum()
  end

  @doc "Whether `promotion` is for `product`, by itself or by its category."
  def matches?(_promotion, %{consignment: true}), do: false

  def matches?(%Promotion{targets: targets}, product) do
    Enum.any?(targets, fn target ->
      (target.product_id && target.product_id == product.id) ||
        (target.category_id && target.category_id == product.category_id)
    end)
  end

  # Whole numbers compare and sort by themselves, a Decimal doesn't. Prices and
  # discounts have two decimals, as stored, so nothing is lost.
  defp cents(amount), do: amount |> Decimal.mult(100) |> Decimal.round(0) |> Decimal.to_integer()

  ## A line's own discount

  defp own(promotions), do: Enum.filter(promotions, &(&1.kind in ["percent", "amount"]))

  # {discount, promotion}: the largest, on a tie the oldest promotion's.
  defp own_discount(line, promotions) do
    promotions
    |> Enum.filter(&matches?(&1, line.product))
    |> Enum.map(&{discount_for(&1, line), &1})
    |> Enum.min_by(fn {off, promotion} -> {-cents(off), promotion.id} end, fn -> @none end)
  end

  # A percent of the line, floored to the rupiah, or rupiah per unit; never more
  # than the line.
  defp discount_for(%Promotion{kind: kind, value: value}, line) do
    full = Decimal.mult(line.unit_price, line.quantity)

    off =
      case kind do
        "percent" -> full |> Decimal.mult(value) |> Decimal.div(100) |> Decimal.round(0, :floor)
        "amount" -> Decimal.mult(value, line.quantity)
      end

    Decimal.min(off, full)
  end

  ## Buy X, get Y free

  # Which lines are which promotion's: %{place => {discount, promotion}}.
  defp claim(entries, promotions, claims) do
    promotions
    |> Enum.map(&{best_set(entries, &1), &1})
    |> Enum.filter(fn {set, _promotion} -> set.gain > 0 end)
    |> Enum.min_by(fn {set, promotion} -> {-set.gain, promotion.id} end, fn -> nil end)
    |> case do
      nil ->
        claims

      {%{free: free}, promotion} ->
        {taken, left} = Enum.split_with(entries, &is_map_key(free, &1.place))

        taken
        |> Map.new(&{&1.place, {Decimal.mult(&1.line.unit_price, free[&1.place]), promotion}})
        |> Map.merge(claims)
        |> then(&claim(left, List.delete(promotions, promotion), &1))
    end
  end

  # The lines the promotion does best with: only those without a discount of
  # their own, or also the ones that are better off in a set. On a tie the
  # former, so that a line keeps its own.
  defp best_set(entries, promotion) do
    matching =
      entries
      |> Enum.filter(&matches?(promotion, &1.line.product))
      |> Enum.sort_by(&{-&1.price, &1.own, &1.line.product.id, -&1.line.quantity, &1.place})

    [Enum.filter(matching, &(&1.own == 0)), leave_out(matching, promotion)]
    |> Enum.map(&lay_out(&1, promotion))
    |> Enum.max_by(& &1.gain)
  end

  # Leaves out, one by one, the lines whose own discount is worth at least what
  # the free units are worth more with them; each time the one worth the most.
  defp leave_out(entries, promotion) do
    with_all = lay_out(entries, promotion).value

    entries
    |> Enum.filter(&(&1.own > 0))
    |> Enum.map(&{lay_out(List.delete(entries, &1), promotion).value + &1.own - with_all, &1})
    |> Enum.filter(fn {gain, _entry} -> gain >= 0 end)
    |> Enum.max_by(fn {gain, _entry} -> gain end, fn -> nil end)
    |> case do
      nil -> entries
      {_gain, entry} -> entries |> List.delete(entry) |> leave_out(promotion)
    end
  end

  # The units of `entries` (dearest first) in sets: `free`, how many units of
  # each line in a full set are free (0 when it only helped to fill it);
  # `value`, what those are worth; `gain`, that less the discounts the lines
  # give up for it.
  defp lay_out(entries, promotion) do
    size = promotion.buy_quantity + promotion.free_quantity
    units = entries |> Enum.map(& &1.line.quantity) |> Enum.sum()
    in_sets = units - rem(units, size)

    {_from, set} =
      Enum.reduce(entries, {0, %{free: %{}, value: 0, gain: 0}}, fn entry, {from, set} ->
        to = min(from + entry.line.quantity, in_sets)
        {to, if(to > from, do: add_line(set, entry, free_units(from, to, promotion)), else: set)}
      end)

    set
  end

  defp add_line(set, entry, free) do
    value = free * entry.price

    %{
      free: Map.put(set.free, entry.place, free),
      value: set.value + value,
      gain: set.gain + value - entry.own
    }
  end

  # Of the units `from` up to (not including) `to`, counted from 0: in each set
  # the last `free_quantity` are free.
  defp free_units(from, to, promotion),
    do: free_before(to, promotion) - free_before(from, promotion)

  defp free_before(unit, %{buy_quantity: buy, free_quantity: free}),
    do: div(unit, buy + free) * free + max(rem(unit, buy + free) - buy, 0)
end
