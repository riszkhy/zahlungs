defmodule ZahlungsWeb.CashierOptionsTest do
  @moduledoc "Options and notes on the cashier screen of a coffee store."
  use ZahlungsWeb.ConnCase, async: true

  import Zahlungs.AccountsFixtures
  import Zahlungs.CatalogFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Accounts, Catalog, LocalTime, MenuOptions, Promotions, Sales}
  alias ZahlungsWeb.CashierLive

  setup do
    store = coffee_store_fixture()
    cashier = user_on_shift_fixture(%{store_id: store.id})
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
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
      store: store,
      cashier: cashier,
      admin: admin,
      kopi: kopi,
      size: size,
      sugar: sugar,
      extra: extra,
      socket: mount_live(CashierLive, cashier)
    }
  end

  # What the popup's form sends for these options.
  defp pick(ctx, names, more \\ %{}) do
    answers =
      for group <- [ctx.size, ctx.sugar, ctx.extra],
          ids = for(o <- group.options, o.name in names, do: "#{o.id}"),
          ids != [],
          into: %{},
          do: {"#{group.id}", if(group.kind == "one", do: hd(ids), else: ids)}

    Map.merge(%{"pick" => answers, "note" => ""}, more)
  end

  defp tap_menu(socket, product), do: event(socket, "add", %{"id" => product.id})

  defp add(socket, ctx, names, more \\ %{}),
    do: socket |> tap_menu(ctx.kopi) |> event("pick_submit", pick(ctx, names, more))

  defp cart(socket),
    do: Enum.map(socket.assigns.cart, &{&1.quantity, MenuOptions.label(&1.options), &1.note})

  defp button(html, form) do
    [tag] = Regex.run(~r/<button[^>]*form="#{form}"[^>]*>.*?<\/button>/s, html)
    tag
  end

  describe "the popup" do
    test "opens on a tap, with the defaults chosen", ctx do
      socket = tap_menu(ctx.socket, ctx.kopi)
      assert socket.assigns.cart == []
      html = html(socket)

      for text <- [
            "Ukuran",
            "Reguler",
            "Besar",
            "+5.000",
            "Gula",
            "Tambahan",
            "Oat milk",
            "Catatan"
          ] do
        assert html =~ text
      end

      normal = option_id(ctx.sugar, "Normal")
      [input] = Regex.run(~r/<input[^>]*value="#{normal}"[^>]*>/, html)
      assert input =~ "checked"

      # Ukuran has no default: it must be chosen.
      assert html =~ "Pilih Ukuran dulu."
      assert button(html, "option-picker-form") =~ "disabled"

      socket = event(socket, "pick_change", pick(ctx, ["Besar", "Normal"]))
      html = html(socket)
      refute html =~ "Pilih Ukuran dulu."
      refute button(html, "option-picker-form") =~ "disabled"
      assert button(html, "option-picker-form") =~ "Rp 23.000"
      refute socket |> event("pick_cancel") |> html() =~ "option-picker-form"
    end

    test "adds the choice; the same again is one line, another is its own", ctx do
      socket =
        ctx.socket
        |> add(ctx, ["Besar", "Normal", "Extra shot"])
        |> add(ctx, ["Reguler", "Tanpa"], %{"note" => " es sedikit "})
        |> add(ctx, ["Besar", "Normal", "Extra shot"])

      assert cart(socket) == [
               {2, "Besar, Normal, Extra shot", nil},
               {1, "Reguler, Tanpa", "es sedikit"}
             ]

      assert Decimal.equal?(socket.assigns.total, 2 * 29_000 + 18_000)
      html = html(socket)
      assert html =~ "Besar, Normal, Extra shot"
      assert html =~ "Catatan: es sedikit"

      [first, second] = Enum.map(socket.assigns.cart, & &1.id)
      socket = socket |> event("inc", %{"id" => second}) |> event("dec", %{"id" => first})
      assert [{1, _, _}, {2, _, _}] = cart(socket)

      assert [{1, "Besar, Normal, Extra shot", nil}] =
               socket |> event("remove", %{"id" => second}) |> cart()
    end

    test "the price follows a promotion", ctx do
      today = LocalTime.today(ctx.store)

      {:ok, _} =
        Promotions.create_promotion(ctx.admin, %{
          name: "Promo",
          kind: "percent",
          value: "10",
          starts_on: today,
          ends_on: today,
          product_ids: [ctx.kopi.id]
        })

      html =
        CashierLive
        |> mount_live(ctx.cashier)
        |> tap_menu(ctx.kopi)
        |> event("pick_change", pick(ctx, ["Besar", "Normal", "Extra shot"]))
        |> html()

      assert button(html, "option-picker-form") =~ "Rp 26.100"
    end

    test "a minimum spend isn't in the popup's price, the cart has it", ctx do
      Zahlungs.PromotionsFixtures.spend_fixture("20000", "5000")
      chosen = pick(ctx, ["Besar", "Normal", "Extra shot"])
      socket = CashierLive |> mount_live(ctx.cashier) |> tap_menu(ctx.kopi)

      assert socket |> event("pick_change", chosen) |> html() |> button("option-picker-form") =~
               "Rp 29.000"

      assert Decimal.equal?(event(socket, "pick_submit", chosen).assigns.total, 24_000)
    end

    test "a menu item without options goes straight in; a scanned one with options asks", ctx do
      teh = menu_fixture(%{name: "Teh Tarik"})
      socket = ctx.socket |> event("search", %{"q" => "Teh"}) |> tap_menu(teh)
      assert [{1, "", nil}] = cart(socket)
      assert socket.assigns.picker == nil

      socket = event(ctx.socket, "scan", %{"q" => ctx.kopi.sku})
      assert socket.assigns.cart == []
      assert html(socket) =~ "option-picker-form"
      assert socket.assigns.search == ""
    end

    test "answers that don't hold add nothing", ctx do
      other = option_group_fixture(products: [menu_fixture()])
      gid = "#{ctx.size.id}"
      ids = Enum.map(ctx.size.options, &"#{&1.id}")
      good = pick(ctx, ["Reguler", "Normal"])

      for bad <- [
            %{},
            %{"pick" => "x"},
            pick(ctx, ["Normal"]),
            put_in(good, ["pick", gid], ids),
            put_in(good, ["pick", gid], "abc"),
            put_in(good, ["pick", gid], %{"a" => "b"}),
            put_in(good, ["pick", "#{other.id}"], "#{hd(other.options).id}"),
            Map.put(good, "note", String.duplicate("a", 101))
          ] do
        socket = ctx.socket |> tap_menu(ctx.kopi) |> event("pick_submit", bad)
        assert socket.assigns.cart == [], inspect(bad)
        assert socket.assigns.picker, inspect(bad)
      end

      # Nothing is open: a second click on the way.
      assert ctx.socket |> event("pick_submit", good) |> cart() == []
    end

    test "an option sold out while the popup was open is told, not added", ctx do
      socket = tap_menu(ctx.socket, ctx.kopi)
      :ok = MenuOptions.set_available(ctx.admin, option_id(ctx.extra, "Oat milk"), false)
      socket = event(socket, "pick_submit", pick(ctx, ["Reguler", "Normal", "Oat milk"]))
      assert socket.assigns.cart == []
      html = html(socket)
      assert html =~ "Pilihan berubah. Periksa lagi."
      refute html =~ "Oat milk"
    end

    test "reads the options when it opens, not when the tiles were loaded", ctx do
      :ok = MenuOptions.set_available(ctx.admin, option_id(ctx.extra, "Oat milk"), false)

      {:ok, _} =
        MenuOptions.save_group(ctx.admin, ctx.size, %{
          options: [%{id: option_id(ctx.size, "Besar"), name: "Besar", price: 7000}]
        })

      html = ctx.socket |> tap_menu(ctx.kopi) |> html()
      assert html =~ "+7.000"
      refute html =~ "Oat milk"

      # No question left: straight in. Off the menu: told.
      for group <- [ctx.size, ctx.sugar, ctx.extra],
          do: :ok = MenuOptions.delete_group(ctx.admin, group.id)

      assert [{1, "", nil}] = ctx.socket |> tap_menu(ctx.kopi) |> cart()

      {:ok, _} = Catalog.set_product_active(ctx.kopi, false)
      socket = tap_menu(ctx.socket, ctx.kopi)
      assert socket.assigns.cart == [] and socket.assigns.picker == nil
      assert flash(socket, :error) == "Es Kopi Susu sudah tidak dijual."
    end

    test "a menu item taken off the menu meanwhile", ctx do
      socket = tap_menu(ctx.socket, ctx.kopi)
      {:ok, _} = Catalog.set_product_active(ctx.kopi, false)
      socket = event(socket, "pick_submit", pick(ctx, ["Reguler", "Normal"]))
      assert socket.assigns.cart == [] and socket.assigns.picker == nil
      assert flash(socket, :error) == "Es Kopi Susu sudah tidak dijual."
    end
  end

  describe "Ubah" do
    test "changes the whole line, or one of it", ctx do
      socket = Enum.reduce(1..3, ctx.socket, fn _, s -> add(s, ctx, ["Reguler", "Normal"]) end)
      [%{id: id}] = socket.assigns.cart
      socket = event(socket, "edit_line", %{"id" => id})
      html = html(socket)
      assert html =~ "Berlaku untuk"
      assert html =~ "Semua (3)"
      assert button(html, "option-picker-form") =~ "Rp 54.000"

      one = pick(ctx, ["Reguler", "Normal"], %{"note" => "tanpa es", "scope" => "one"})
      assert button(html(event(socket, "pick_change", one)), "option-picker-form") =~ "Rp 18.000"

      assert socket |> event("pick_submit", one) |> cart() ==
               [{2, "Reguler, Normal", nil}, {1, "Reguler, Normal", "tanpa es"}]

      all = pick(ctx, ["Besar", "Normal"], %{"scope" => "all"})
      assert socket |> event("pick_submit", all) |> cart() == [{3, "Besar, Normal", nil}]
    end

    test "names an option that is gone, for as long as it is open", ctx do
      socket = add(ctx.socket, ctx, ["Reguler", "Normal", "Oat milk"])
      :ok = MenuOptions.set_available(ctx.admin, option_id(ctx.extra, "Oat milk"), false)
      [%{id: id}] = socket.assigns.cart

      socket = event(socket, "edit_line", %{"id" => id})
      assert html(socket) =~ "Oat milk sudah tidak ada."
      answer = pick(ctx, ["Reguler", "Normal"], %{"note" => "panas"})
      socket = event(socket, "pick_change", answer)
      assert html(socket) =~ "Oat milk sudah tidak ada."
      assert socket |> event("pick_submit", answer) |> cart() == [{1, "Reguler, Normal", "panas"}]
    end

    test "of a menu item taken off the menu says so", ctx do
      socket = add(ctx.socket, ctx, ["Reguler", "Normal"])
      {:ok, _} = Catalog.set_product_active(ctx.kopi, false)
      [%{id: id}] = socket.assigns.cart
      socket = event(socket, "edit_line", %{"id" => id})
      assert socket.assigns.picker == nil
      assert flash(socket, :error) == "Es Kopi Susu sudah tidak dijual."
    end

    test "a note on a menu item without options", ctx do
      teh = menu_fixture(%{name: "Teh Tarik"})

      socket =
        ctx.socket
        |> event("search", %{"q" => "Teh"})
        |> tap_menu(teh)
        |> event("edit_line", %{"id" => teh.id})

      refute html(socket) =~ "Berlaku untuk"
      assert socket |> event("pick_submit", %{"note" => "panas"}) |> cart() == [{1, "", "panas"}]
    end

    test "not for goods", ctx do
      goods = product_fixture(%{name: "Air Mineral", stock: 0})
      {:ok, _} = Catalog.update_product(store_scope(ctx.store), goods, %{stock: 5})
      socket = ctx.socket |> event("search", %{"q" => "Air"}) |> tap_menu(goods)
      assert [{1, "", nil}] = cart(socket)
      refute html(socket) =~ "edit_line"
      assert event(socket, "edit_line", %{"id" => goods.id}).assigns.picker == nil
    end
  end

  describe "paying" do
    defp pay(socket), do: event(socket, "set_amount_paid", %{"value" => "1000000"})

    test "the sale has the options and the note, and the popup shows them", ctx do
      socket =
        ctx.socket
        |> add(ctx, ["Besar", "Normal"], %{"note" => "es sedikit"})
        |> pay()
        |> event("review_checkout")

      [popup] = Regex.run(~r/id="confirm-sale".*/s, html(socket))
      assert popup =~ "Besar, Normal"
      assert popup =~ "Catatan: es sedikit"

      sale = event(socket, "confirm_checkout").assigns.last_sale
      assert [%{note: "es sedikit", options: [%{name: "Besar"}, %{name: "Normal"}]}] = sale.items
      assert Decimal.equal?(sale.total, 23_000)
    end

    test "an option turned off before Bayar: the line is marked, nothing is sold", ctx do
      socket = ctx.socket |> add(ctx, ["Besar", "Normal", "Extra shot"]) |> pay()
      :ok = MenuOptions.set_available(ctx.admin, option_id(ctx.size, "Besar"), false)
      socket = event(socket, "review_checkout")

      refute socket.assigns.confirming_sale
      assert flash(socket, :error) == "Es Kopi Susu: Besar sudah tidak ada. Periksa lagi."
      assert html(socket) =~ "Pilih Ukuran"
      assert Decimal.equal?(socket.assigns.total, 24_000)
      refute socket.assigns.can_checkout

      # Still incomplete: said again, not sold.
      socket = event(socket, "review_checkout")
      refute socket.assigns.confirming_sale
      assert flash(socket, :error) == "Lengkapi pilihan Es Kopi Susu: Ukuran."

      [%{id: id}] = socket.assigns.cart

      socket =
        socket
        |> event("edit_line", %{"id" => id})
        |> event("pick_submit", pick(ctx, ["Reguler", "Normal", "Extra shot"]))

      assert socket.assigns.can_checkout
    end

    test "turned off between Bayar and the confirmation: refused, then shown", ctx do
      socket = ctx.socket |> add(ctx, ["Reguler", "Normal", "Extra shot"]) |> pay()
      socket = event(socket, "review_checkout")
      assert socket.assigns.confirming_sale
      :ok = MenuOptions.delete_group(ctx.admin, ctx.extra.id)

      socket = event(socket, "confirm_checkout")
      assert Sales.list_sales(scope(ctx.cashier)) == []
      assert flash(socket, :error) == "Es Kopi Susu: Extra shot sudah tidak ada. Periksa lagi."
      assert [{1, "Reguler, Normal", nil}] = cart(socket)
      assert Decimal.equal?(socket.assigns.total, 18_000)

      # The group is gone, so nothing is missing and it can be sold.
      socket = socket |> event("review_checkout") |> event("confirm_checkout")
      assert Decimal.equal?(socket.assigns.last_sale.total, 18_000)
    end

    test "a new price of an option is shown before the money is taken", ctx do
      socket = ctx.socket |> add(ctx, ["Besar", "Normal"]) |> pay()

      {:ok, _} =
        MenuOptions.save_group(ctx.admin, ctx.size, %{
          options: [%{id: option_id(ctx.size, "Besar"), name: "Besar", price: 7000}]
        })

      socket = event(socket, "review_checkout")
      refute socket.assigns.confirming_sale
      assert Decimal.equal?(socket.assigns.total, 25_000)
      assert event(socket, "review_checkout").assigns.confirming_sale
    end
  end

  test "Tunda and Lanjutkan keep the choice; what is gone is named", ctx do
    socket =
      ctx.socket
      |> add(ctx, ["Besar", "Normal", "Extra shot"], %{"note" => "es sedikit"})
      |> event("hold", %{"note" => "Budi"})

    assert socket.assigns.cart == []
    [held] = Zahlungs.HeldCarts.list(ctx.cashier)
    :ok = MenuOptions.set_available(ctx.admin, option_id(ctx.extra, "Extra shot"), false)

    socket = event(socket, "resume_held", %{"id" => held.id})
    assert cart(socket) == [{1, "Besar, Normal", "es sedikit"}]
    assert flash(socket, :info) == "Es Kopi Susu: Extra shot sudah tidak ada."
  end

  test "a retail store's cart has nothing of this" do
    user = user_on_shift_fixture()
    product = product_fixture(%{name: "Sabun"})
    socket = CashierLive |> mount_live(user) |> tap_menu(product)
    html = html(socket)
    assert [{1, "", nil}] = cart(socket)
    refute html =~ "edit_line"
    refute html =~ "option-picker"
    refute html =~ "Ukuran"
  end

  describe "buy 2 get 1" do
    setup ctx do
      today = LocalTime.today(ctx.store)

      {:ok, promotion} =
        Promotions.create_promotion(ctx.admin, %{
          name: "Ngopi Bertiga",
          kind: "buy_get",
          buy_quantity: 2,
          free_quantity: 1,
          starts_on: today,
          ends_on: today,
          product_ids: [ctx.kopi.id]
        })

      %{promotion: promotion, socket: mount_live(CashierLive, ctx.cashier)}
    end

    test "every choice of the menu item counts, the plain one is free", ctx do
      two = ctx.socket |> add(ctx, ["Besar", "Normal"]) |> add(ctx, ["Besar", "Normal"])
      assert html(two) =~ "Beli 2 gratis 1: tambah 1 Es Kopi Susu lagi, gratis"

      three = add(two, ctx, ["Reguler", "Normal"])
      refute html(three) =~ "lagi, gratis"
      assert length(three.assigns.priced_cart) == 2

      free = Enum.filter(three.assigns.priced_cart, &Decimal.positive?(&1.discount))
      assert [%{quantity: 1, discount: discount, unit_price: price}] = free
      assert Decimal.equal?(discount, price)
      assert Decimal.equal?(price, 18_000)
    end

    test "the reminder names the choice when the cart has it at two prices", ctx do
      both = ctx.socket |> add(ctx, ["Besar", "Normal"]) |> add(ctx, ["Reguler", "Normal"])

      assert html(both) =~
               "Beli 2 gratis 1: tambah 1 Es Kopi Susu (Reguler, Normal) lagi, gratis"
    end

    test "or says it is the one without extras", ctx do
      teh = menu_fixture(%{name: "Es Teh", price: Decimal.new(8000)})

      lemon =
        option_group_fixture(
          name: "Ekstra",
          kind: "many",
          options: [{"Lemon", 2000, 500}],
          products: [teh]
        )

      today = LocalTime.today(ctx.store)

      {:ok, _} =
        Promotions.create_promotion(ctx.admin, %{
          name: "Ngeteh Bertiga",
          kind: "buy_get",
          buy_quantity: 2,
          free_quantity: 1,
          starts_on: today,
          ends_on: today,
          product_ids: [teh.id]
        })

      with_lemon = %{
        "pick" => %{"#{lemon.id}" => ["#{option_id(lemon, "Lemon")}"]},
        "note" => ""
      }

      socket =
        CashierLive
        |> mount_live(ctx.cashier)
        |> tap_menu(teh)
        |> event("pick_submit", with_lemon)
        |> tap_menu(teh)
        |> event("pick_submit", %{"pick" => %{}, "note" => ""})

      assert html(socket) =~ "tambah 1 Es Teh (tanpa tambahan) lagi, gratis"
    end

    test "a table's order of three has one free as soon as it is taken", ctx do
      {:ok, _} = Zahlungs.Tables.set_count(ctx.admin, ctx.store, 1)
      [table] = Zahlungs.Tables.list(ctx.store)

      line = %{
        product_id: ctx.kopi.id,
        quantity: 3,
        option_ids: [option_id(ctx.size, "Reguler"), option_id(ctx.sugar, "Normal")],
        note: ""
      }

      {:ok, order} = Zahlungs.TableOrders.place(table.token, "Budi", [line])

      socket =
        ctx.socket
        |> event("toggle_table_orders")
        |> event("take_table_order", %{"id" => order.id})

      assert Decimal.equal?(socket.assigns.total, 36_000)
      assert html(socket) =~ "Ngopi Bertiga"
    end
  end
end
