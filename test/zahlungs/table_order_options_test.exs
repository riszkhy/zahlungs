defmodule Zahlungs.TableOrderOptionsTest do
  @moduledoc "Options and notes on orders from a table's QR code."
  # Not async, as table_orders_test.exs: writing tables takes gap locks.
  use Zahlungs.DataCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.CatalogFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{MenuOptions, TableOrders, Tables}

  setup do
    {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
    store = coffee_store_fixture(%{name: "Kedai Contoh"})
    {:ok, _} = Tables.set_count(admin, store, 1)
    [table] = Tables.list(store)
    cashier = user_on_shift_fixture(%{store_id: store.id})
    kopi = menu_fixture(%{name: "Es Kopi Susu", price: Decimal.new(18_000)})
    size = option_group_fixture(name: "Ukuran", products: [kopi])

    sugar =
      option_group_fixture(
        name: "Gula",
        products: [kopi],
        options: [%{name: "Normal", preselected: true}, %{name: "Tanpa"}]
      )

    extra =
      option_group_fixture(
        name: "Tambahan",
        kind: "many",
        options: [{"Extra shot", 6000, 2500}, {"Oat milk", 8000, 5000}],
        products: [kopi]
      )

    %{
      admin: admin,
      store: store,
      token: table.token,
      cashier: cashier,
      kopi: kopi,
      size: size,
      sugar: sugar,
      extra: extra
    }
  end

  defp ids(ctx, names) do
    for group <- [ctx.size, ctx.sugar, ctx.extra],
        option <- group.options,
        option.name in names,
        do: option.id
  end

  defp line(ctx, names, more \\ %{}) do
    Map.merge(
      %{product_id: ctx.kopi.id, quantity: "1", option_ids: ids(ctx, names), note: ""},
      more
    )
  end

  defp place(ctx, lines), do: TableOrders.place(ctx.token, "Budi", lines)

  defp shape(order),
    do: Enum.map(order.items, &{&1.quantity, Enum.map(&1.options, fn o -> o.name end), &1.note})

  describe "place/3" do
    test "keeps the names of the options and the note", ctx do
      {:ok, order} =
        place(ctx, [
          line(ctx, ["Oat milk", "Normal", "Besar"], %{quantity: "2", note: "  es  sedikit "}),
          line(ctx, ["Reguler", "Tanpa"])
        ])

      expected = [
        {2, ["Besar", "Normal", "Oat milk"], "es sedikit"},
        {1, ["Reguler", "Tanpa"], nil}
      ]

      assert shape(order) == expected
      assert [listed] = TableOrders.list_open(ctx.cashier)
      assert shape(listed) == expected
      {:ok, taken} = TableOrders.take(ctx.cashier, order.id)
      assert shape(taken) == expected

      assert hd(hd(taken.items).options).option_id == option_id(ctx.size, "Besar")
    end

    test "refuses what isn't on offer for that menu item", ctx do
      other = option_group_fixture(products: [menu_fixture()])

      theirs =
        in_org(organization_fixture(), fn -> option_group_fixture(name: "Es").options end)

      :ok = MenuOptions.set_available(ctx.admin, option_id(ctx.extra, "Oat milk"), false)
      good = ids(ctx, ["Besar", "Normal"])

      for bad <- [hd(other.options).id, hd(theirs).id, option_id(ctx.extra, "Oat milk"), 0] do
        assert place(ctx, [line(ctx, [], %{option_ids: [bad | good]})]) ==
                 {:error, {:options_changed, "Es Kopi Susu"}}
      end

      assert place(ctx, [line(ctx, ["Besar", "Reguler", "Normal"])]) ==
               {:error, {:options_changed, "Es Kopi Susu"}}
    end

    test "names the group that isn't answered", ctx do
      assert place(ctx, [line(ctx, ["Normal"])]) ==
               {:error, {:options_missing, "Es Kopi Susu", ["Ukuran"]}}

      assert place(ctx, %{"#{ctx.kopi.id}" => "2"}) ==
               {:error, {:options_missing, "Es Kopi Susu", ["Ukuran", "Gula"]}}
    end

    test "a note is at most 100 characters", ctx do
      long = &line(ctx, ["Besar", "Normal"], %{note: String.duplicate("a", &1)})
      assert place(ctx, [long.(101)]) == {:error, :note_too_long}
      assert {:ok, _} = place(ctx, [long.(100)])
    end

    test "something chosen or noted without a quantity is asked about, not dropped", ctx do
      teh = menu_fixture(%{name: "Teh Tarik"})
      fine = %{product_id: teh.id, quantity: "1"}
      asked = {:error, {:quantity_needed, "Es Kopi Susu"}}

      for blank <- ["", " ", nil] do
        assert place(ctx, [fine, line(ctx, ["Besar", "Normal"], %{quantity: blank})]) == asked
        assert place(ctx, [fine, line(ctx, [], %{quantity: blank, note: "es"})]) == asked
      end
    end

    test "what was left alone, or set to 0, is left out", ctx do
      teh = menu_fixture(%{name: "Teh Tarik"})
      fine = %{product_id: teh.id, quantity: "1"}
      only_tea = [{1, [], nil}]
      place = fn line -> with {:ok, order} <- place(ctx, [line, fine]), do: shape(order) end

      assert place.(line(ctx, [], %{quantity: ""})) == only_tea
      # A radio can't be unticked: 0 takes it out.
      assert place.(line(ctx, ["Besar"], %{quantity: "0", note: "es sedikit"})) == only_tea
      # The menu item left after the page opened.
      {:ok, _} = Zahlungs.Catalog.set_product_active(ctx.kopi, false)
      assert place.(line(ctx, ["Normal"], %{quantity: ""})) == only_tea

      assert place(ctx, [line(ctx, [], %{quantity: ""})]) == {:error, :empty}
    end

    test "at most 20 lines, also of one menu item; odd input is refused", ctx do
      lines = for _ <- 1..20, do: line(ctx, ["Besar", "Normal"])
      assert {:ok, %{items: items}} = place(ctx, lines)
      assert length(items) == 20
      assert place(ctx, [line(ctx, ["Besar"]) | lines]) == {:error, :too_many_lines}

      assert place(ctx, [line(ctx, ["Besar"], %{quantity: "21"})]) == {:error, :invalid_quantity}
      assert place(ctx, [line(ctx, ["Besar"], %{product_id: "x"})]) == {:error, :not_on_menu}
      assert place(ctx, "x") == {:error, :empty}

      long = String.duplicate("9", 400_000)
      assert place(ctx, [line(ctx, ["Besar"], %{quantity: long})]) == {:error, :invalid_quantity}
      assert place(ctx, [line(ctx, ["Besar"], %{product_id: long})]) == {:error, :not_on_menu}

      # One letter on the screen, 41 characters in the database.
      accents = "a" <> String.duplicate("\u0301", 40)
      fine = [line(ctx, ["Besar", "Normal"])]
      assert TableOrders.place(ctx.token, accents, fine) == {:error, :name_required}
    end
  end

  describe "menu/1" do
    defp row(ctx, product),
      do: Enum.find(TableOrders.menu(ctx.store), &(&1.product.id == product.id))

    test "the price is the cheapest way to have it", ctx do
      row = row(ctx, ctx.kopi)
      assert Decimal.equal?(row.price, 18_000)
      assert row.from?
      assert Enum.map(row.groups, & &1.name) == ["Ukuran", "Gula", "Tambahan"]

      dear = menu_fixture(%{name: "Affogato", price: Decimal.new(18_000)})

      option_group_fixture(
        name: "Rasa",
        options: [{"Vanila", 3000, 0}, {"Kopi", 4000, 0}],
        products: [dear]
      )

      assert Decimal.equal?(row(ctx, dear).price, 21_000)

      Zahlungs.PromotionsFixtures.promotion_fixture(%{product_ids: [dear.id], value: "10"})
      assert Decimal.equal?(row(ctx, dear).price, 18_900)
    end

    test "from? only when a choice can make it dearer", ctx do
      free = menu_fixture(%{name: "Teh"})

      option_group_fixture(
        name: "Es",
        options: [%{name: "Banyak"}, %{name: "Sedikit"}],
        products: [free]
      )

      refute row(ctx, free).from?

      plain = menu_fixture(%{name: "Air"})
      assert %{groups: [], from?: false} = row(ctx, plain)

      for option <- ctx.extra.options ++ [Enum.at(ctx.size.options, 1)],
          do: :ok = MenuOptions.set_available(ctx.admin, option.id, false)

      row = row(ctx, ctx.kopi)
      refute row.from?
      assert Enum.map(row.groups, & &1.name) == ["Ukuran", "Gula"]
    end
  end
end
