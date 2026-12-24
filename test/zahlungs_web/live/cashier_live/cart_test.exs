defmodule ZahlungsWeb.CashierLive.CartTest do
  use ExUnit.Case, async: true

  alias Zahlungs.Catalog.Product
  alias Zahlungs.MenuOptions.{Group, Option}
  alias ZahlungsWeb.CashierLive.Cart

  defp product(attrs \\ []) do
    struct(
      %Product{id: 12, name: "Es Kopi Susu", kind: "menu", price: d(18_000), stock: 999},
      attrs
    )
  end

  defp d(n), do: Decimal.new(n)

  defp option(id, name, price, attrs \\ []),
    do: struct(%Option{id: id, name: name, price: d(price), cost: d(0)}, attrs)

  defp size(attrs \\ []),
    do: %Group{
      name: "Ukuran",
      kind: "one",
      options: [option(1, "Reguler", 0), option(2, "Besar", 5000, attrs)]
    }

  defp extra, do: %Group{name: "Tambahan", kind: "many", options: [option(3, "Extra shot", 6000)]}

  defp line(ids, quantity \\ 1, note \\ nil),
    do: Cart.line(product(), quantity, Zahlungs.MenuOptions.fit([size(), extra()], ids), note)

  defp shape(cart),
    do: Enum.map(cart, &{&1.quantity, Zahlungs.MenuOptions.label(&1.options), &1.note})

  test "a line's price includes its options; a plain line is known by its product" do
    assert Decimal.equal?(line([2, 3]).unit_price, 29_000)
    assert line([]).missing == ["Ukuran"]
    assert %{id: "12", options: [], missing: [], note: nil} = Cart.line(product(), 1)
  end

  test "the same choice is one line, another choice or note is its own" do
    cart =
      [line([1]), line([3, 2]), line([2, 3], 2), line([1], 1, "tanpa es"), line([1])]
      |> Enum.reduce([], &Cart.add(&2, &1))

    assert shape(cart) == [
             {2, "Reguler", nil},
             {3, "Besar, Extra shot", nil},
             {1, "Reguler", "tanpa es"}
           ]

    assert cart |> Enum.map(& &1.id) |> Enum.uniq() |> length() == 3
  end

  test "a quantity stays between 1 and the stock" do
    cart = Cart.add([line([1], 998)], line([1], 5))
    assert [%{quantity: 999, id: id}] = cart
    assert [%{quantity: 1}] = Cart.set_quantity(cart, id, 0)
    assert [%{quantity: 999}] = Cart.set_quantity(cart, id, 2000)
    assert Cart.set_quantity(cart, "lain", 5) == cart
    assert Cart.remove(cart, id) == []
    assert Cart.remove(cart, "lain") == cart
  end

  test "a line is changed as a whole, or one of it" do
    cart = [line([1], 3), line([2])]
    id = hd(cart).id

    assert shape(Cart.replace(cart, id, line([3, 1]), :all)) ==
             [{3, "Reguler, Extra shot", nil}, {1, "Besar", nil}]

    assert shape(Cart.replace(cart, id, line([1], 1, "tanpa es"), :one)) ==
             [{2, "Reguler", nil}, {1, "Reguler", "tanpa es"}, {1, "Besar", nil}]

    # Into what another line already is: they become one.
    assert shape(Cart.replace(cart, id, line([2]), :all)) == [{4, "Besar", nil}]

    assert shape(Cart.replace(cart, id, line([2]), :one)) == [
             {2, "Reguler", nil},
             {2, "Besar", nil}
           ]

    # Left as it was.
    assert shape(Cart.replace(cart, id, line([1]), :one)) == shape(cart)
    assert Cart.replace(cart, "lain", line([2]), :all) == cart
  end

  test "complete only with something in it and nothing left to choose" do
    refute Cart.complete?([])
    refute Cart.complete?([line([1]), line([3])])
    assert Cart.complete?([line([1])])
    assert Cart.incomplete([line([1]), line([3])]).missing == ["Ukuran"]
  end

  describe "refresh/3" do
    test "takes today's prices and keeps what still holds" do
      products = %{12 => product(price: d(20_000))}
      assert {[line], []} = Cart.refresh([line([2, 3], 2)], products, %{12 => [size(), extra()]})
      assert Decimal.equal?(line.unit_price, 31_000)
      assert line.quantity == 2
    end

    test "names what is dropped, and joins lines that became the same" do
      cart = [line([1]), line([1, 3], 2)]
      products = %{12 => product()}

      assert {[line], [{"Es Kopi Susu", ["Extra shot"]}]} =
               Cart.refresh(cart, products, %{12 => [size()]})

      assert %{quantity: 3, missing: []} = line
    end

    test "a sold-out answer is asked again; a new group asks too" do
      products = %{12 => product()}
      sold_out = %{12 => [size(available: false)]}

      assert {[%{missing: ["Ukuran"], options: []}], [{_, ["Besar"]}]} =
               Cart.refresh([line([2])], products, sold_out)

      plain = Cart.line(product(), 1)
      assert {[%{missing: ["Ukuran"]}], []} = Cart.refresh([plain], products, %{12 => [size()]})
    end

    test "a product that is gone stays as it was: the sale answers for it" do
      cart = [line([2])]
      assert Cart.refresh(cart, %{}, %{}) == {cart, []}
    end

    test "goods keep their line and the stock the screen knew" do
      water = product(id: 7, kind: "goods", stock: 5)
      cart = [Cart.line(water, 2)]
      changed = %{7 => %{water | price: d(4000), stock: 1}}
      assert {[%{quantity: 2, stock: 5, id: "7"} = line], []} = Cart.refresh(cart, changed, %{})
      assert Decimal.equal?(line.unit_price, 4000)
    end
  end
end
