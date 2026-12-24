defmodule ZahlungsWeb.TableOrderOptionsTest do
  @moduledoc "Options and notes on the public order page (`/m/:token`)."
  # Not async, as table_order_controller_test.exs.
  use ZahlungsWeb.ConnCase, async: false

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
    teh = menu_fixture(%{name: "Teh Tarik", price: Decimal.new(12_000)})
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

    n = System.unique_integer([:positive])

    %{
      admin: admin,
      cashier: cashier,
      path: "/m/#{table.token}",
      kopi: kopi,
      teh: teh,
      size: size,
      sugar: sugar,
      extra: extra,
      ip: {10, rem(div(n, 65_536), 256), rem(div(n, 256), 256), rem(n, 256)}
    }
  end

  defp send_form(ctx, items, more \\ %{}) do
    build_conn()
    |> Map.put(:remote_ip, ctx.ip)
    |> post(ctx.path, Map.merge(%{"name" => "Budi", "items" => items}, more))
  end

  # An entry of the coffee, as the page sends it.
  defp entry(ctx, names, quantity, note \\ "") do
    pick =
      for group <- [ctx.size, ctx.sugar, ctx.extra],
          ids = for(o <- group.options, o.name in names, do: "#{o.id}"),
          ids != [],
          into: %{},
          do: {"#{group.id}", if(group.kind == "one", do: hd(ids), else: ids)}

    %{"quantity" => quantity, "note" => note, "pick" => pick}
  end

  # The menu item's part of the page.
  defp part(html, product) do
    [part] = Regex.run(~r/<li id="menu-#{product.id}".*?<\/li>/s, html)
    part
  end

  defp input(html, name, value) do
    Enum.find(
      List.flatten(Regex.scan(~r/<input[^>]*>/, html)),
      &(&1 =~ ~s(name="#{name}") and &1 =~ ~s(value="#{value}"))
    )
  end

  defp orders(ctx), do: TableOrders.list_open(ctx.cashier)

  test "a menu item with options is closed, with its choices inside", ctx do
    :ok = MenuOptions.set_available(ctx.admin, option_id(ctx.extra, "Oat milk"), false)
    html = ctx.conn |> get(ctx.path) |> html_response(200)
    kopi = part(html, ctx.kopi)

    assert kopi =~ "<details"
    refute kopi =~ ~r/<details[^>]* open/
    assert kopi =~ "mulai Rp 18.000"
    for text <- ["Ukuran", "Besar", "+5.000", "Extra shot", "+6.000"], do: assert(kopi =~ text)
    refute kopi =~ "Oat milk"

    key = "items[#{ctx.kopi.id}]"
    assert kopi =~ ~s(name="#{key}[quantity]")
    assert kopi =~ ~s(name="#{key}[note]")
    normal = input(kopi, "#{key}[pick][#{ctx.sugar.id}]", option_id(ctx.sugar, "Normal"))
    assert normal =~ ~s(type="radio") and normal =~ "checked"
    refute input(kopi, "#{key}[pick][#{ctx.size.id}]", option_id(ctx.size, "Besar")) =~ "checked"

    assert input(kopi, "#{key}[pick][#{ctx.extra.id}][]", option_id(ctx.extra, "Extra shot")) =~
             ~s(type="checkbox")

    # In a closed part the browser would stop the form without a word.
    refute kopi =~ "required"
    refute kopi =~ ~s(type="number")
  end

  test "one without options has its quantity in sight", ctx do
    teh = ctx.conn |> get(ctx.path) |> html_response(200) |> part(ctx.teh)
    [before, _] = String.split(teh, "<details", parts: 2)
    assert before =~ ~s(name="items[#{ctx.teh.id}][quantity]")
    assert before =~ "Rp 12.000"
    refute teh =~ "mulai"
    assert teh =~ ~s(name="items[#{ctx.teh.id}][note]")
    refute teh =~ "pilihan lain"
  end

  test "Enter in a field sends the order, not Tambah dengan pilihan lain", ctx do
    html = ctx.conn |> get(ctx.path) |> html_response(200)
    [first | _] = Regex.run(~r/<button[^>]*>/, html)
    refute first =~ "more"
  end

  test "sending keeps the choices and the notes", ctx do
    id = ctx.kopi.id

    conn =
      send_form(ctx, %{
        "#{id}" => entry(ctx, ["Besar", "Normal", "Extra shot"], "2", "es sedikit"),
        "#{id}-2" => entry(ctx, ["Reguler", "Tanpa"], "1"),
        "#{ctx.teh.id}" => %{"quantity" => "1", "note" => "panas"}
      })

    assert redirected_to(conn) == ctx.path
    [order] = orders(ctx)

    assert Enum.sort(Enum.map(order.items, &{&1.name, &1.quantity, names(&1), &1.note})) == [
             {"Es Kopi Susu", 1, ["Reguler", "Tanpa"], nil},
             {"Es Kopi Susu", 2, ["Besar", "Normal", "Extra shot"], "es sedikit"},
             {"Teh Tarik", 1, [], "panas"}
           ]
  end

  defp names(item), do: Enum.map(item.options, & &1.name)

  test "Tambah dengan pilihan lain adds an entry, orders nothing and isn't counted", ctx do
    id = ctx.kopi.id

    items = %{
      "#{id}" => entry(ctx, ["Besar", "Tanpa"], "2", "es <sedikit>"),
      "#{ctx.teh.id}" => %{"quantity" => "3"}
    }

    html =
      for _ <- 1..12, reduce: nil do
        _ -> ctx |> send_form(items, %{"more" => "#{id}"}) |> html_response(200)
      end

    kopi = part(html, ctx.kopi)
    assert kopi =~ ~r/<details[^>]* open/
    assert input(kopi, "items[#{id}][quantity]", "2")
    assert input(kopi, "items[#{id}][note]", "es &lt;sedikit&gt;")

    assert input(kopi, "items[#{id}][pick][#{ctx.size.id}]", option_id(ctx.size, "Besar")) =~
             "checked"

    assert input(kopi, "items[#{id}-2][quantity]", "")

    assert input(kopi, "items[#{id}-2][pick][#{ctx.sugar.id}]", option_id(ctx.sugar, "Normal")) =~
             "checked"

    assert html |> part(ctx.teh) |> input("items[#{ctx.teh.id}][quantity]", "3")
    assert html =~ ~s(value="Budi")
    assert orders(ctx) == []

    assert ctx |> send_form(items) |> redirected_to() == ctx.path
  end

  test "a refused order says which menu item, and keeps what was typed", ctx do
    id = "#{ctx.kopi.id}"

    said = fn entry ->
      html = ctx |> send_form(%{id => entry}) |> html_response(200)
      assert part(html, ctx.kopi) =~ ~r/<details[^>]* open/
      [_, error] = Regex.run(~r/role="alert"[^>]*>\s*(.*?)\s*<\/p>/s, html)
      {error, html}
    end

    {error, html} = said.(entry(ctx, ["Normal", "Oat milk"], "2", "es sedikit"))
    assert error == "Pilih Ukuran untuk Es Kopi Susu."
    assert input(html, "items[#{id}][quantity]", "2")
    assert input(html, "items[#{id}][note]", "es sedikit")
    oat = option_id(ctx.extra, "Oat milk")
    assert input(html, "items[#{id}][pick][#{ctx.extra.id}][]", oat) =~ "checked"

    assert {"Isi jumlah untuk Es Kopi Susu, atau 0 bila tidak jadi.", _} =
             said.(entry(ctx, ["Besar", "Normal"], ""))

    assert {"Catatan paling banyak 100 huruf.", _} =
             said.(entry(ctx, ["Besar", "Normal"], "1", String.duplicate("a", 101)))

    :ok = MenuOptions.set_available(ctx.admin, oat, false)

    assert {"Pilihan Es Kopi Susu berubah. Periksa lagi.", html} =
             said.(entry(ctx, ["Besar", "Normal", "Oat milk"], "1"))

    refute html =~ "Oat milk"
    assert orders(ctx) == []
  end

  test "a page opened before options existed gets a question, not an error", ctx do
    html = ctx |> send_form(%{"#{ctx.kopi.id}" => "2"}) |> html_response(200)
    assert html =~ "Pilih Ukuran, Gula untuk Es Kopi Susu."
    assert input(html, "items[#{ctx.kopi.id}][quantity]", "2")

    assert ctx |> send_form(%{"#{ctx.teh.id}" => "2"}) |> redirected_to() == ctx.path
  end

  test "crafted params never crash it", ctx do
    for {items, more} <- [
          {"x", %{}},
          {%{"#{ctx.kopi.id}" => ["1"]}, %{}},
          {%{"#{ctx.kopi.id}" => %{"quantity" => %{"a" => "1"}, "pick" => "x"}}, %{}},
          {%{}, %{"more" => "x"}},
          {%{}, %{"more" => %{"a" => "b"}}},
          {%{}, %{"name" => %{"a" => "b"}}}
        ] do
      assert ctx |> send_form(items, more) |> html_response(200)
    end
  end
end
