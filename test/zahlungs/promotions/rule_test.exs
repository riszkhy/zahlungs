defmodule Zahlungs.Promotions.RuleTest do
  @moduledoc """
  What promotions take off a cart: "buy X, get Y free" over the whole cart, and
  how it goes with a line's own percent or rupiah discount. No database.
  """
  use ExUnit.Case, async: true

  alias Zahlungs.Promotions.{Promotion, PromotionTarget, Rule}

  @drinks 9
  @food 8

  defp d(value), do: Decimal.new(value)

  defp promo(id, kind, terms, targets) do
    struct(
      %Promotion{
        id: id,
        name: "P#{id}",
        kind: kind,
        value: d(0),
        targets: Enum.map(targets, fn target -> struct(PromotionTarget, [target]) end)
      },
      terms
    )
  end

  defp percent(id, value, targets), do: promo(id, "percent", [value: d(value)], targets)

  defp buy_get(id, buy, free, targets \\ [category_id: @drinks]),
    do: promo(id, "buy_get", [buy_quantity: buy, free_quantity: free], targets)

  # A line of product `id`, a drink unless told otherwise.
  defp line(id, quantity, price, product \\ %{}) do
    product = Map.merge(%{id: id, category_id: @drinks, consignment: false}, product)
    %{product: product, quantity: quantity, unit_price: d(price)}
  end

  defp discounts(lines, promotions) do
    lines |> Rule.apply(promotions) |> Enum.map(&Decimal.to_integer(&1.discount))
  end

  defp promotion_ids(lines, promotions),
    do: lines |> Rule.apply(promotions) |> Enum.map(& &1.promotion_id)

  describe "buy 2, get 1 free" do
    setup do
      %{promotions: [buy_get(1, 2, 1)]}
    end

    test "nothing until the set is full, then the cheapest of it", %{promotions: promotions} do
      assert discounts([line(1, 2, 20_000)], promotions) == [0]
      assert promotion_ids([line(1, 2, 20_000)], promotions) == [nil]
      assert discounts([line(1, 3, 20_000)], promotions) == [20_000]

      lines = [line(1, 1, 25_000), line(2, 1, 20_000), line(3, 1, 5_000)]
      assert discounts(lines, promotions) == [0, 0, 5_000]
    end

    test "one free for every full set, dearest units first", %{promotions: promotions} do
      # What is left over is paid, though it is the cheapest.
      assert discounts([line(1, 3, 20_000), line(2, 1, 5_000)], promotions) == [20_000, 0]
      assert discounts([line(1, 3, 20_000), line(2, 3, 5_000)], promotions) == [20_000, 5_000]
      assert discounts([line(1, 7, 10_000)], promotions) == [20_000]
    end

    test "one product on two lines counts together", %{promotions: promotions} do
      lines = [line(1, 2, 20_000), line(1, 1, 20_000)]

      assert discounts(lines, promotions) == [0, 20_000]
      assert discounts(Enum.reverse(lines), promotions) == [20_000, 0]

      # The paid ones belong to the promotion too, for its report.
      for line <- Rule.apply(lines, promotions) do
        assert {line.promotion_id, line.promotion_name} == {1, "P1"}
      end
    end

    test "a line outside every full set isn't the promotion's", %{promotions: promotions} do
      lines = [line(1, 3, 20_000), line(2, 1, 5_000)]
      assert promotion_ids(lines, promotions) == [1, nil]
    end

    test "only what the promotion is for counts", %{promotions: promotions} do
      food = line(3, 1, 20_000, %{category_id: @food})

      assert discounts([line(1, 2, 20_000), food], promotions) == [0, 0]

      lines = [line(1, 1, 20_000), line(2, 2, 18_000), food]
      assert discounts(lines, promotions) == [0, 18_000, 0]

      chosen = [buy_get(1, 2, 1, product_id: 1, product_id: 3)]
      assert discounts([line(1, 2, 20_000), food], chosen) == [0, 20_000]
      assert discounts([line(1, 2, 20_000), line(2, 1, 20_000)], chosen) == [0, 0]
    end

    test "consignment products are neither counted nor free", %{promotions: promotions} do
      consigned = line(2, 1, 20_000, %{consignment: true})
      lines = [line(1, 2, 20_000), consigned]

      assert discounts(lines, promotions) == [0, 0]
      assert promotion_ids(lines, promotions) == [nil, nil]
      assert discounts([line(1, 3, 20_000), consigned], promotions) == [20_000, 0]
    end

    test "the lines come back in the order given, with all they had", %{promotions: promotions} do
      lines = [
        Map.put(line(3, 1, 5_000), :note, "tanpa gula"),
        Map.put(line(1, 1, 25_000), :note, nil),
        Map.put(line(2, 1, 20_000), :note, "dingin")
      ]

      result = Rule.apply(lines, promotions)

      assert Enum.map(result, &Map.drop(&1, [:discount, :promotion_id, :promotion_name])) == lines
      assert Rule.apply([], promotions) == []
    end
  end

  test "other sizes: buy 1 get 1, buy 3 get 2" do
    assert discounts([line(1, 4, 10_000)], [buy_get(1, 1, 1)]) == [20_000]
    assert discounts([line(1, 4, 10_000)], [buy_get(1, 3, 2)]) == [0]
    assert discounts([line(1, 5, 10_000)], [buy_get(1, 3, 2)]) == [20_000]
  end

  describe "with a discount of the line's own" do
    test "the line takes whichever takes off more, never both" do
      promotions = [percent(1, 10, product_id: 1), buy_get(2, 2, 1)]

      assert discounts([line(1, 2, 20_000)], promotions) == [4_000]
      assert promotion_ids([line(1, 2, 20_000)], promotions) == [1]

      assert discounts([line(1, 3, 20_000)], promotions) == [20_000]
      assert promotion_ids([line(1, 3, 20_000)], promotions) == [2]

      # The fourth is on the same line, and a line has one promotion.
      assert discounts([line(1, 4, 20_000)], promotions) == [20_000]
    end

    test "a line that gains more by its own discount stays out of the set" do
      promotions = [percent(1, 10, product_id: 1), buy_get(2, 2, 1)]
      lines = [line(1, 1, 25_000), line(2, 3, 20_000)]

      assert discounts(lines, promotions) == [2_500, 20_000]
      assert promotion_ids(lines, promotions) == [1, 2]
    end

    test "on a tie the line keeps its own" do
      promotions = [buy_get(1, 2, 1), percent(2, 100, product_id: 1)]
      lines = [line(1, 1, 10_000), line(2, 2, 10_000)]

      assert discounts(lines, promotions) == [10_000, 0]
      assert promotion_ids(lines, promotions) == [2, nil]
    end
  end

  test "of two for the same product the larger discount wins, on a tie the older" do
    lines = [line(1, 3, 20_000)]

    assert promotion_ids(lines, [buy_get(1, 2, 1), buy_get(2, 1, 1)]) == [1]
    assert discounts([line(1, 4, 20_000)], [buy_get(1, 2, 1), buy_get(2, 1, 1)]) == [40_000]
    assert promotion_ids([line(1, 4, 20_000)], [buy_get(1, 2, 1), buy_get(2, 1, 1)]) == [2]
    assert promotion_ids(lines, [buy_get(7, 2, 1), buy_get(3, 2, 1)]) == [3]
  end

  test "what one promotion leaves is for the next" do
    lines = [line(1, 3, 20_000), line(2, 2, 5_000, %{category_id: @food})]
    promotions = [buy_get(1, 2, 1), buy_get(2, 1, 1, category_id: @drinks, category_id: @food)]

    # Buy 1 get 1 over all five takes 25.000, more than 20.000 from the drinks.
    assert discounts(lines, [hd(promotions)]) == [20_000, 0]
    assert Enum.sum(discounts(lines, promotions)) == 25_000

    lines = [line(1, 3, 20_000), line(2, 2, 5_000, %{category_id: @food})]
    promotions = [buy_get(1, 2, 1), buy_get(2, 1, 1, category_id: @food)]
    assert discounts(lines, promotions) == [20_000, 5_000]
    assert promotion_ids(lines, promotions) == [1, 2]
  end

  test "a minimum-spend promotion takes nothing off a line, whatever it is for" do
    spend = promo(1, "spend_amount", [value: d(10_000), min_spend: d(100)], product_id: 1)
    others = [percent(2, 10, product_id: 5), buy_get(3, 2, 1)]
    lines = [line(1, 2, 20_000), line(5, 1, 30_000, %{category_id: @food})]

    assert Rule.apply(lines, [spend | others]) == Rule.apply(lines, others)
    assert Rule.reminders(lines, [spend | others]) == Rule.reminders(lines, others)
    assert [_] = Rule.reminders(lines, others)
  end

  describe "reminders" do
    defp reminders(lines, promotions),
      do: lines |> Rule.reminders(promotions) |> Enum.map(&{&1.promotion_id, &1.add})

    test "when only the free ones are missing" do
      promotions = [buy_get(1, 2, 1)]

      line = line(1, 2, 20_000)

      assert Rule.reminders([line], promotions) ==
               [%{promotion_id: 1, offer: "Beli 2 gratis 1", add: 1, line: line}]

      added =
        for quantity <- 1..5, do: {quantity, reminders([line(1, quantity, 20_000)], promotions)}

      assert added == [{1, []}, {2, [{1, 1}]}, {3, []}, {4, []}, {5, [{1, 1}]}]

      assert reminders([], promotions) == []
      assert reminders([line(1, 1, 20_000), line(2, 1, 5_000)], promotions) == [{1, 1}]
    end

    test "says what to add: the cheapest there is stock for" do
      promotions = [buy_get(1, 2, 1)]
      named = fn lines -> for r <- Rule.reminders(lines, promotions), do: r.line.product.id end

      assert named.([line(1, 1, 25_000), line(2, 1, 5_000)]) == [2]
      assert named.([line(2, 1, 5_000), line(1, 1, 25_000)]) == [2]

      # At the same price either is free, but only one is in stock.
      sold_out = Map.put(line(1, 1, 20_000), :stock, 1)
      assert named.([sold_out, line(2, 1, 20_000)]) == [2]
    end

    test "says how many" do
      promotions = [buy_get(1, 3, 2)]

      assert reminders([line(1, 2, 20_000)], promotions) == []
      assert reminders([line(1, 3, 20_000)], promotions) == [{1, 2}]
      assert reminders([line(1, 4, 20_000)], promotions) == [{1, 1}]
    end

    test "not when one more would raise the total" do
      # At 60% off, two cost 16.000 and three with one free 40.000.
      promotions = [percent(1, 60, product_id: 1), buy_get(2, 2, 1)]
      assert reminders([line(1, 2, 20_000)], promotions) == []

      # The free one is worth its price, but a line gives up its 5% for it.
      lines = [line(1, 1, 20_000), line(2, 1, 20_000)]
      assert reminders(lines, [percent(1, 5, product_id: 1), buy_get(2, 2, 1)]) == []

      # Here two come free for one more, which is worth giving up the 5%.
      lines = [line(1, 1, 20_000), line(2, 3, 20_000)]
      assert reminders(lines, [percent(1, 5, product_id: 1), buy_get(2, 3, 2)]) == [{2, 1}]
    end

    test "only when there is stock to add" do
      promotions = [buy_get(1, 2, 1)]

      stocked = fn id, quantity, price, stock ->
        Map.put(line(id, quantity, price), :stock, stock)
      end

      assert reminders([stocked.(1, 2, 20_000, 3)], promotions) == [{1, 1}]
      assert reminders([stocked.(1, 2, 20_000, 2)], promotions) == []
      assert reminders([stocked.(1, 3, 20_000, 4)], [buy_get(1, 3, 2)]) == []

      # Room only on the dearer one, and one more of that costs money.
      lines = [stocked.(1, 1, 25_000, 9), stocked.(2, 1, 20_000, 1)]
      assert reminders(lines, promotions) == []
    end

    test "not for consignment products or another kind of promotion" do
      consigned = line(1, 2, 20_000, %{consignment: true})
      assert reminders([consigned], [buy_get(1, 2, 1)]) == []
      assert reminders([line(1, 2, 20_000)], [percent(1, 10, product_id: 1)]) == []
    end

    test "one for each promotion, the oldest first" do
      lines = [line(1, 2, 20_000), line(2, 1, 5_000, %{category_id: @food})]
      promotions = [buy_get(5, 1, 1, category_id: @food), buy_get(2, 2, 1)]
      assert reminders(lines, promotions) == [{2, 1}, {5, 1}]
    end

    test "whatever the cart, what it promises is true" do
      :rand.seed(:exsss, {4, 5, 6})

      shown =
        for _ <- 1..500 do
          own = [percent(1, Enum.random(5..60), product_id: 1), percent(2, 10, product_id: 5)]
          promotions = own ++ [random_buy_get(3), random_buy_get(4)]
          lines = random_cart()
          now = total(lines, promotions)

          for %{add: add, line: line} <- Rule.reminders(lines, promotions) do
            place = Enum.find_index(lines, &(&1 == line))
            more = List.update_at(lines, place, &%{&1 | quantity: &1.quantity + add})

            assert Decimal.compare(total(more, promotions), now) != :gt,
                   "#{add} more of line #{place} isn't free: #{describe(lines)}, #{terms(promotions)}"
          end
        end

      assert shown |> List.flatten() |> length() > 100
    end
  end

  describe "any cart" do
    setup do
      :rand.seed(:exsss, {1, 2, 3})
      :ok
    end

    test "alone, one more unit never costs more than its price" do
      for _ <- 1..500 do
        promotions = [random_buy_get(1)]
        lines = random_cart()
        place = Enum.random(0..(length(lines) - 1))
        more = List.update_at(lines, place, &%{&1 | quantity: &1.quantity + 1})
        price = Enum.at(lines, place).unit_price

        assert Decimal.compare(
                 total(more, promotions),
                 Decimal.add(total(lines, promotions), price)
               ) != :gt,
               "adding one to line #{place} of #{describe(lines)} costs more, #{terms(promotions)}"
      end
    end

    test "with others, the order doesn't matter and nobody pays more for it" do
      for _ <- 1..500 do
        own = [percent(1, Enum.random(5..60), product_id: 1), percent(2, 10, product_id: 5)]
        promotions = own ++ [random_buy_get(3), random_buy_get(4)]
        lines = random_cart()
        priced = Rule.apply(lines, promotions)
        total = total(lines, promotions)
        cart = "#{describe(lines)}, #{terms(promotions)}"

        assert Decimal.equal?(total(Enum.shuffle(lines), promotions), total), "order: #{cart}"
        assert Decimal.compare(total, total(lines, own)) != :gt, "dearer: #{cart}"

        for line <- priced do
          assert Decimal.compare(line.discount, 0) != :lt, "below 0: #{cart}"
          full = Decimal.mult(line.unit_price, line.quantity)
          assert Decimal.compare(line.discount, full) != :gt, "above the line: #{cart}"
        end
      end
    end
  end

  # Products 1-4 are drinks, 5-6 food; one product may be on several lines, with
  # its options making it dearer.
  defp random_cart do
    prices = Map.new(1..6, &{&1, Enum.random([5_000, 8_000, 15_000, 18_000, 20_000, 25_000])})

    for _ <- 1..Enum.random(1..6) do
      id = Enum.random(1..6)
      price = prices[id] + Enum.random([0, 0, 0, 3_000, 5_000])
      line(id, Enum.random(1..5), price, %{category_id: if(id > 4, do: @food, else: @drinks)})
    end
  end

  defp random_buy_get(id) do
    buy = Enum.random(1..4)
    buy_get(id, buy, Enum.random(1..buy), category_id: Enum.random([@drinks, @food]))
  end

  defp total(lines, promotions) do
    lines
    |> Rule.apply(promotions)
    |> Enum.reduce(d(0), fn line, total ->
      line.unit_price
      |> Decimal.mult(line.quantity)
      |> Decimal.sub(line.discount)
      |> Decimal.add(total)
    end)
  end

  defp describe(lines),
    do: Enum.map_join(lines, " + ", &"#{&1.quantity}x#{&1.unit_price} (#{&1.product.id})")

  defp terms(promotions),
    do:
      Enum.map_join(
        promotions,
        ", ",
        &"#{&1.kind} #{&1.value} #{&1.buy_quantity}+#{&1.free_quantity}"
      )
end
