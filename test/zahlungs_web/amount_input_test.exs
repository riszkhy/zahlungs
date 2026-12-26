defmodule ZahlungsWeb.AmountInputTest do
  use ExUnit.Case, async: true

  alias ZahlungsWeb.AmountInput

  test "typed reads rupiah with or without thousands dots, and keeps a minus" do
    for {typed, plain} <- [
          {"150.000", "150000"},
          {"150000", "150000"},
          {"1.500,50", "1500.50"},
          {"-5.000", "-5000"},
          {"", ""},
          {" - ", ""},
          {nil, ""}
        ] do
      assert AmountInput.typed(typed) == plain
      assert AmountInput.typed(typed, "amount") == plain
    end
  end

  test "typed reads a percent's dot or comma as its decimal point" do
    assert AmountInput.typed("2.5", "percent") == "2.5"
    assert AmountInput.typed(" 2,5 ", "percent") == "2.5"
    assert AmountInput.typed("abc", "percent") == "abc"
  end

  test "typed_params leaves out what wasn't sent" do
    assert AmountInput.typed_params(%{"a" => "1.000", "n" => "1.000"}, ["a", "b"]) ==
             %{"a" => "1000", "n" => "1.000"}
  end

  test "what show puts in the field reads back as the same amount" do
    for {plain, shown} <- [
          {Decimal.new("10150.00"), "10.150"},
          {"1500.5", "1.500,50"},
          {"-5000", "-5.000"},
          {"0", "0"},
          {nil, ""},
          {"", ""}
        ] do
      assert AmountInput.show(plain) == shown

      if shown != "",
        do: assert(Decimal.equal?(AmountInput.typed(shown), Decimal.new(plain)))
    end

    assert AmountInput.show(Decimal.new("2.50"), "percent") == "2,5"
    assert AmountInput.show(Decimal.new("10.00"), "percent") == "10"
    assert AmountInput.show("abc", "percent") == "abc"
    assert AmountInput.show(Decimal.new("2500.00"), "amount") == "2.500"
  end

  test "show_whole has no cents for the hook to misread" do
    assert AmountInput.show_whole(Decimal.new("20000.00")) == "20.000"
    assert AmountInput.show_whole("1500.5") == "1.500"
    assert AmountInput.show_whole("") == ""
  end

  test "strict refuses what would be read as another amount" do
    for {typed, plain} <- [
          {"1.500.000", "1500000"},
          {"1500000", "1500000"},
          {"Rp 1.500.000,00", "1500000.00"},
          {"1.500,50", "1500.50"},
          {"", ""},
          {nil, ""}
        ],
        do: assert(AmountInput.strict(typed) == {:ok, plain})

    assert AmountInput.strict("-5.000") == {:error, "isi tanpa tanda minus"}

    for typed <- ["1500000.00", "1,500,000", "1.50", "abc"],
        do: assert(AmountInput.strict(typed) == {:error, "tulis seperti 1.500.000"})
  end
end
