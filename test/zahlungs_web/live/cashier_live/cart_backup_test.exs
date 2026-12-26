defmodule ZahlungsWeb.CashierLive.CartBackupTest do
  use ExUnit.Case, async: true

  alias Zahlungs.Catalog.Product
  alias ZahlungsWeb.CashierLive.CartBackup

  @copy %{
    "v" => 1,
    "user_id" => 1,
    "shift_id" => 2,
    "key" => "k",
    "items" => [[10, 2, "1000", [], nil]],
    "discount" => "",
    "tax" => "",
    "amount_paid" => "5000",
    "payment_method" => "cash",
    "transfer_account_id" => nil,
    "customer_id" => nil,
    "down_payment" => "",
    "due_date" => "2026-12-31",
    "table_order_id" => nil
  }

  describe "parse/1" do
    test "reads a copy" do
      assert {:ok, %{items: [item], amount_paid: "5000", key: "k"}} = CartBackup.parse(@copy)
      assert %{product_id: 10, quantity: 2, option_ids: [], note: nil} = item
      assert Decimal.equal?(item.price, Decimal.new("1000"))
    end

    test "reads options and a note" do
      copy = %{@copy | "items" => [[10, 1, "20000", [3, 4], "es sedikit"]]}

      assert {:ok, %{items: [%{option_ids: [3, 4], note: "es sedikit"}]}} =
               CartBackup.parse(copy)
    end

    test "refuses what isn't a copy" do
      huge = 9_223_372_036_854_775_808
      item = fn changes -> [Enum.reduce(changes, [10, 1, "1000", [], nil], &put_at/2)] end

      bad = [
        nil,
        "x",
        [],
        %{},
        %{@copy | "v" => 2},
        %{@copy | "user_id" => "1"},
        %{@copy | "shift_id" => nil},
        %{@copy | "key" => 5},
        %{@copy | "items" => "x"},
        %{@copy | "items" => ["x"]},
        %{@copy | "items" => [[10, 2]]},
        %{@copy | "items" => List.duplicate([10, 1, "1000", [], nil], 501)},
        %{@copy | "items" => item.([{0, "10"}])},
        %{@copy | "items" => item.([{0, huge}])},
        %{@copy | "items" => item.([{1, -1}])},
        %{@copy | "items" => item.([{1, 1_000_001}])},
        %{@copy | "items" => item.([{2, "abc"}])},
        %{@copy | "items" => item.([{2, "1e999999999"}])},
        %{@copy | "items" => item.([{2, 1000}])},
        %{@copy | "items" => item.([{3, "x"}])},
        %{@copy | "items" => item.([{3, [huge]}])}
      ]

      for copy <- bad, do: assert(CartBackup.parse(copy) == :error, inspect(copy, limit: 20))
    end

    defp put_at({index, value}, item), do: List.replace_at(item, index, value)

    test "leaves out amounts, ids and a method it doesn't know" do
      copy = %{
        @copy
        | "payment_method" => "bitcoin",
          "tax" => 5,
          "discount" => "1e999999999",
          "amount_paid" => String.duplicate("9", 40),
          "customer_id" => "7",
          "due_date" => "besok",
          "items" => [[10, 1, "1000", [], 5]]
      }

      assert {:ok, parsed} = CartBackup.parse(copy)
      assert %{payment_method: "cash", tax: "", discount: "", amount_paid: ""} = parsed
      assert %{customer_id: nil, due_date: nil, items: [%{note: nil}]} = parsed
    end

    test "keeps the cents and the sign as they were typed" do
      copy = %{@copy | "discount" => "1500.50", "tax" => "-5"}
      assert {:ok, %{discount: "1500.50", tax: "-5"}} = CartBackup.parse(copy)
    end
  end

  describe "rebuild/4" do
    defp product(id, attrs \\ %{}) do
      struct(
        %Product{
          id: id,
          name: "Barang #{id}",
          kind: "goods",
          price: Decimal.new(1000),
          stock: 10,
          active: true,
          consignment: false
        },
        attrs
      )
    end

    defp item(id, attrs \\ %{}),
      do:
        Map.merge(
          %{product_id: id, quantity: 1, price: Decimal.new(1000), option_ids: [], note: nil},
          attrs
        )

    defp rebuild(items, products, groups \\ %{}, type \\ "retail"),
      do: CartBackup.rebuild(items, Map.new(products, &{&1.id, &1}), groups, type)

    test "an unchanged cart comes back without a word" do
      assert {[%{product_id: 1, quantity: 3}], []} =
               rebuild([item(1, %{quantity: 3})], [product(1)])
    end

    test "today's price, and what can't be sold, are told in the cart's order" do
      products = [
        product(1, %{price: Decimal.new(1500)}),
        product(2, %{stock: 1}),
        product(3, %{active: false}),
        product(5, %{stock: 0})
      ]

      items = [item(4), item(1), item(2, %{quantity: 3}), item(3), item(5), item(6)]

      assert {[%{product_id: 1}, %{product_id: 2, quantity: 1}], notes} =
               rebuild(items, products)

      assert notes == [
               "Harga Barang 1 berubah.",
               "Jumlah Barang 2 dikurangi ke 1 (sisa stok).",
               "Barang 3 dihapus: tidak dijual lagi.",
               "Barang 5 dihapus: stok habis.",
               "Barang yang sudah dihapus dari katalog dikeluarkan."
             ]
    end

    test "a menu item isn't sold in a retail store" do
      menu = product(1, %{kind: "menu", stock: 999})
      assert {[], ["Barang 1 dihapus: tidak dijual lagi."]} = rebuild([item(1)], [menu])
      assert {[_line], []} = rebuild([item(1)], [menu], %{}, "coffee")
    end

    test "a line sent twice doesn't get past the stock" do
      assert {[%{quantity: 10}], _} =
               rebuild([item(1, %{quantity: 8}), item(1, %{quantity: 8})], [product(1)])
    end
  end
end
