defmodule Zahlungs.Promotions.SpendTest do
  @moduledoc """
  What a minimum spend takes off a cart whose lines already have their own
  promotions, each line's share of it, and what the cashier is told. No database.
  """
  use ExUnit.Case, async: true

  alias Zahlungs.Promotions
  alias Zahlungs.Promotions.{Promotion, PromotionTarget, Rule, Spend}

  defp d(value), do: Decimal.new(value)

  defp spend(id, min_spend, off),
    do: promo(id, "spend_amount", value: d(off), min_spend: d(min_spend))

  defp spend_percent(id, min_spend, percent, most \\ nil),
    do:
      promo(id, "spend_percent",
        value: d(percent),
        min_spend: d(min_spend),
        max_discount: most && d(most)
      )

  # Off product 1 only.
  defp own(id, kind, value),
    do: promo(id, kind, value: d(value), targets: [%PromotionTarget{product_id: 1}])

  defp promo(id, kind, terms),
    do: struct(%Promotion{id: id, name: "P#{id}", kind: kind, value: d(0), targets: []}, terms)

  defp line(id, quantity, price, consignment \\ false) do
    product = %{id: id, category_id: 9, consignment: consignment}
    %{product: product, quantity: quantity, unit_price: d(price)}
  end

  defp titipan(price), do: line(7, 1, price, true)

  defp price(lines, promotions), do: lines |> Rule.apply(promotions) |> Spend.spend(promotions)

  # What the cart's spend takes off, whole rupiah.
  defp off(lines, promotions) do
    {_lines, %{spend_discount: discount}} = price(lines, promotions)
    Decimal.to_integer(discount)
  end

  defp shares(lines, promotions) do
    {lines, _spend} = price(lines, promotions)
    Enum.map(lines, &Decimal.to_integer(&1.spend_discount))
  end

  defp net(line),
    do: line.unit_price |> Decimal.mult(line.quantity) |> Decimal.sub(line.discount)

  defp sum(amounts), do: Enum.reduce(amounts, d(0), &Decimal.add/2)

  defp reminder(lines, promotions),
    do: lines |> Rule.apply(promotions) |> Spend.spend_reminder(promotions)

  describe "rupiah off a spend" do
    setup do
      %{promotions: [spend(1, 100_000, 10_000)]}
    end

    test "from the minimum spend on, once", %{promotions: promotions} do
      assert off([line(1, 1, 99_000)], promotions) == 0
      assert off([line(1, 1, 99_999)], promotions) == 0
      assert off([line(1, 1, 100_000)], promotions) == 10_000
      assert off([line(1, 2, 50_000)], promotions) == 10_000
      assert off([line(1, 1, 250_000)], promotions) == 10_000
    end

    test "says which promotion, as a sale keeps it", %{promotions: promotions} do
      assert {[%{quantity: 1, spend_discount: _}], spend} =
               price([line(1, 1, 100_000)], promotions)

      assert {spend.promotion_id, spend.promotion_name} == {1, "P1"}

      assert {[line], spend} = price([line(1, 1, 99_000)], promotions)
      assert {spend.promotion_id, spend.promotion_name} == {nil, nil}
      assert Decimal.equal?(line.spend_discount, 0)
    end

    test "counts what is left after product promotions", %{promotions: promotions} do
      # 120.000 with 10% off is 108.000.
      ten = own(2, "percent", 10)
      assert off([line(1, 1, 120_000)], [ten | promotions]) == 10_000
      assert off([line(1, 1, 110_000)], [ten | promotions]) == 0

      # 104.000 with 5.000 off is 99.000.
      five = [own(2, "amount", 5_000) | promotions]
      assert off([line(1, 1, 104_000)], five) == 0
      assert Decimal.equal?(reminder([line(1, 1, 104_000)], five).missing, 1_000)
    end

    test "a free one isn't spent", %{promotions: promotions} do
      free =
        promo(2, "buy_get",
          buy_quantity: 2,
          free_quantity: 1,
          targets: [%PromotionTarget{product_id: 1}]
        )

      assert off([line(1, 3, 40_000)], [free | promotions]) == 0
      assert off([line(1, 3, 50_000)], [free | promotions]) == 10_000
    end

    test "consignment goods are neither counted nor cut", %{promotions: promotions} do
      assert off([line(1, 1, 90_000), titipan(30_000)], promotions) == 0
      assert shares([line(1, 1, 110_000), titipan(30_000)], promotions) == [10_000, 0]
      assert off([titipan(200_000)], promotions) == 0
    end

    test "nothing to spend on", %{promotions: promotions} do
      assert {[], %{promotion_id: nil}} = price([], promotions)

      # All of it free already.
      all = [own(2, "percent", 100) | promotions]
      assert shares([line(1, 1, 200_000)], all) == [0]
      assert reminder([line(1, 1, 200_000)], all) == nil
    end
  end

  test "a percent of the spend, floored to the rupiah and up to its most" do
    promotions = [spend_percent(1, 100_000, 10, 20_000)]

    assert off([line(1, 1, 99_999)], promotions) == 0
    assert off([line(1, 1, 150_000)], promotions) == 15_000
    assert off([line(1, 1, 300_000)], promotions) == 20_000
    assert off([line(1, 1, 100_005)], promotions) == 10_000
    assert off([line(1, 1, 300_000)], [spend_percent(1, 100_000, 10)]) == 30_000
    assert off([line(1, 1, 100_000)], [spend_percent(1, 100_000, "2.5")]) == 2_500
    assert off([line(1, 1, 100_000)], [spend_percent(1, 100_000, 100)]) == 100_000
  end

  test "of several the one that takes off the most, on a tie the older" do
    tiers = [spend(1, 100_000, 10_000), spend(2, 200_000, 25_000)]
    assert off([line(1, 1, 150_000)], tiers) == 10_000
    assert off([line(1, 1, 200_000)], tiers) == 25_000

    for promotions <- [
          [spend(3, 50_000, 10_000), spend_percent(4, 100_000, 10)],
          [spend_percent(4, 100_000, 10), spend(3, 50_000, 10_000)]
        ] do
      assert {_, %{promotion_id: 3}} = price([line(1, 1, 100_000)], promotions)
    end
  end

  describe "the lines' shares" do
    test "go by what each line costs" do
      lines = [line(1, 4, 20_000), line(2, 2, 14_000)]
      assert shares(lines, [spend(1, 100_000, 10_000)]) == [7_407, 2_593]
      assert shares(Enum.reverse(lines), [spend(1, 100_000, 10_000)]) == [2_593, 7_407]

      # Net of a line's own promotion: 100.000 and 60.000.
      assert shares(
               [line(1, 1, 200_000), line(2, 1, 60_000)],
               [own(2, "percent", 50), spend(1, 100_000, 16_000)]
             ) == [10_000, 6_000]
    end

    test "leave no rupiah over, and none to a line that costs nothing" do
      lines = [line(2, 1, 40_000), line(3, 1, 40_000), line(4, 1, 40_000), line(1, 1, 9_000)]
      promotions = [own(2, "percent", 100), spend(1, 100_000, 10_000)]

      assert shares(lines, promotions) == [3_334, 3_333, 3_333, 0]
    end

    test "are in cents only when a price has them" do
      lines = [line(1, 1, "100000.50"), line(2, 1, "20000")]
      {lines, spend} = price(lines, [spend_percent(1, 100_000, 100)])

      assert Decimal.equal?(spend.spend_discount, 120_000)
      assert Decimal.equal?(sum(Enum.map(lines, & &1.spend_discount)), 120_000)
      for line <- lines, do: assert(Decimal.compare(line.spend_discount, net(line)) != :gt)
    end
  end

  describe "the reminder" do
    test "from half the minimum spend until it is reached" do
      promotions = [spend(1, 100_000, 10_000)]

      assert reminder([], promotions) == nil
      assert reminder([line(1, 1, 49_999)], promotions) == nil
      assert Decimal.equal?(reminder([line(1, 1, 50_000)], promotions).missing, 50_000)
      assert reminder([line(1, 1, 100_000)], promotions) == nil

      assert %{promotion_id: 1, missing: missing, consignment?: false} =
               reminder = reminder([line(1, 1, 92_000)], promotions)

      assert Decimal.equal?(missing, 8_000)
      assert reminder.offer == "Belanja Rp 100.000 potong Rp 10.000"
    end

    test "names the next one that takes off more" do
      tiers = [spend(1, 100_000, 10_000), spend(2, 200_000, 25_000)]
      assert %{promotion_id: 2, missing: missing} = reminder([line(1, 1, 150_000)], tiers)
      assert Decimal.equal?(missing, 50_000)
      assert %{promotion_id: 1} = reminder([line(1, 1, 99_000)], tiers)

      # More to spend for no more off, or for what the one reached gives by then.
      assert reminder([line(1, 1, 150_000)], [hd(tiers), spend(2, 200_000, 10_000)]) == nil

      percent = spend_percent(3, 100_000, 10)
      assert reminder([line(1, 1, 150_000)], [percent, spend(2, 200_000, 20_000)]) == nil
      assert reminder([line(1, 1, 150_000)], [percent, spend(2, 200_000, 20_001)]) != nil
    end

    test "says so when there are goods that don't count" do
      promotions = [spend(1, 100_000, 10_000)]
      lines = [line(1, 1, 92_000), titipan(30_000)]

      assert %{missing: missing, consignment?: true} = reminder(lines, promotions)
      assert Decimal.equal?(missing, 8_000)
    end
  end

  describe "any cart" do
    setup do
      :rand.seed(:exsss, {2026, 12, 28})
      :ok
    end

    test "the shares are the discount, and the order doesn't matter" do
      for _ <- 1..500 do
        {lines, promotions} = random()
        {priced, spend} = price(lines, promotions)
        cart = text(lines, promotions)

        assert Decimal.equal?(sum(Enum.map(priced, & &1.spend_discount)), spend.spend_discount),
               "sum: #{cart}"

        for line <- priced do
          most = if line.product.consignment, do: d(0), else: net(line)
          assert Decimal.compare(line.spend_discount, 0) != :lt, "below 0: #{cart}"
          assert Decimal.compare(line.spend_discount, most) != :gt, "above the line: #{cart}"
          assert Decimal.integer?(line.spend_discount), "cents: #{cart}"
        end

        assert off(Enum.shuffle(lines), promotions) == off(lines, promotions), "order: #{cart}"
      end
    end

    test "what the reminder promises is true" do
      reminders =
        for _ <- 1..500, {lines, promotions} = random(), said = reminder(lines, promotions) do
          more = [line(99, 1, said.missing) | lines]
          {_lines, then} = price(more, promotions)
          cart = text(lines, promotions)

          assert then.promotion_id == said.promotion_id, "another promotion: #{cart}"

          assert Decimal.to_integer(then.spend_discount) > off(lines, promotions),
                 "no more: #{cart}"

          said
        end

      assert length(reminders) > 50
    end
  end

  # A set with more than one free may have some of them in the cart, still paid:
  # filling it makes the spend smaller.
  describe "with \"buy X, get Y free\"" do
    defp buy_get(id, buy, free) do
      promo(id, "buy_get",
        buy_quantity: buy,
        free_quantity: free,
        targets: [%PromotionTarget{product_id: 1}]
      )
    end

    # What the customer pays, whole rupiah.
    defp to_pay(lines, promotions) do
      {lines, %{spend_discount: off}} = price(lines, promotions)
      lines |> Enum.map(&net/1) |> sum() |> Decimal.sub(off) |> Decimal.to_integer()
    end

    test "one more isn't called free when the note then misses its minimum spend" do
      promotions = [buy_get(1, 2, 2), spend(2, 100_000, 10_000)]
      cart = fn teas -> [line(1, teas, 8_000), line(2, 1, 80_000)] end

      assert to_pay(cart.(3), promotions) == 94_000
      assert to_pay(cart.(4), promotions) == 96_000
      assert Promotions.reminders(cart.(3), promotions) == []

      # Without the minimum spend it is free, and so it is well above it.
      assert [%{add: 1}] = Promotions.reminders(cart.(3), [buy_get(1, 2, 2)])
      above = [line(1, 3, 8_000), line(2, 1, 90_000)]
      assert [%{promotion_id: 1, add: 1}] = Promotions.reminders(above, promotions)
    end

    test "what is called free never makes the customer pay more" do
      :rand.seed(:exsss, {20, 26, 1229})

      said =
        for _ <- 1..1_000 do
          {lines, _promotions} = random()
          lines = [line(1, Enum.random(2..7), Enum.random([5_000, 8_000, 12_345])) | tl(lines)]
          set = buy_get(1, 2, Enum.random(1..3))
          # Just reached, so that a little less misses it, for more than one costs.
          reached = to_pay(lines, [set]) - Enum.random(0..9_000)
          promotions = [set, spend(2, max(reached, 16_000), 15_000)]

          for %{add: add, line: line} <- Promotions.reminders(lines, promotions) do
            place = Enum.find_index(lines, &(&1 == line))
            more = List.update_at(lines, place, &%{&1 | quantity: &1.quantity + add})
            assert to_pay(more, promotions) <= to_pay(lines, promotions), inspect(lines)
          end
        end

      assert said |> List.flatten() |> length() > 100
    end
  end

  defp random do
    lines =
      for id <- 1..Enum.random(1..5) do
        price = Enum.random([5_000, 7_500, 12_345, 18_000, 25_000])
        line(id, Enum.random(1..4), price, Enum.random(1..5) == 1)
      end

    promotions = [
      own(1, "percent", Enum.random([5, 33, 100])),
      spend(2, Enum.random([40_000, 60_000, 100_000]), Enum.random([5_000, 7_777, 12_000])),
      spend(3, Enum.random([100_000, 150_000]), Enum.random([10_000, 25_000])),
      spend_percent(4, Enum.random([50_000, 100_000]), Enum.random([5, 10]), 12_000)
    ]

    {lines, Enum.take_random(promotions, 3)}
  end

  defp text(lines, promotions) do
    cart = Enum.map_join(lines, " + ", &"#{&1.quantity}x#{&1.unit_price} (#{&1.product.id})")
    terms = Enum.map_join(promotions, ", ", &"#{&1.id}: #{&1.kind} #{&1.value}/#{&1.min_spend}")
    "#{cart}, #{terms}"
  end
end
