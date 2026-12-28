defmodule ZahlungsWeb.CashierLiveTest do
  @moduledoc """
  Cashier page tests: access and initial render via `get/2`, and the sale /
  shift flows by driving the LiveView's callbacks (see `ZahlungsWeb.LiveDriver`).
  """
  use ZahlungsWeb.ConnCase, async: true

  import Zahlungs.AccountsFixtures
  import Zahlungs.StoresFixtures
  import Zahlungs.CatalogFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.ServicesFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Catalog, Sales, Shifts}
  alias ZahlungsWeb.CashierLive

  # The tag of the input with this name.
  defp input(html, name), do: ~r/<input[^>]*name="#{name}"[^>]*>/ |> Regex.run(html) |> hd()

  # Completing a sale is two steps: the popup, then its confirmation. What
  # can't be sold stops at the first, with its message still there to read.
  defp checkout(socket) do
    reviewed = event(socket, "review_checkout")
    if reviewed.assigns.confirming_sale, do: event(reviewed, "confirm_checkout"), else: reviewed
  end

  describe "/cashier" do
    test "redirects guests to the log in page", %{conn: conn} do
      conn = get(conn, "/cashier")
      assert redirected_to(conn) == "/users/log_in"
    end

    test "prompts to open a shift when the cashier has none", %{conn: conn} do
      conn = conn |> log_in_user(user_fixture()) |> get("/cashier")
      response = html_response(conn, 200)
      assert response =~ "Cashier"
      assert response =~ "Open shift"
      refute response =~ ">Cart<"
    end

    test "shows the cart once a shift is open", %{conn: conn} do
      user = user_fixture()
      {:ok, _shift} = Zahlungs.Shifts.open_shift(scope(user), 100_000)

      conn = conn |> log_in_user(user) |> get("/cashier")
      response = html_response(conn, 200)
      assert response =~ "Cart"
      assert response =~ "Close shift"
    end
  end

  describe "opening a shift" do
    test "opens the shift from the thousands-formatted opening cash" do
      user = user_fixture()

      socket =
        CashierLive |> mount_live(user) |> event("open_shift", %{"opening_cash" => "100.000"})

      assert flash(socket, :info) == "Shift opened."
      assert Decimal.equal?(socket.assigns.shift.opening_cash, Decimal.new("100000"))
      assert Shifts.current_shift(user).id == socket.assigns.shift.id
      assert html(socket) =~ "Close shift"
    end

    test "picks up a shift that was already opened elsewhere" do
      user = user_fixture()
      socket = mount_live(CashierLive, user)
      shift = shift_fixture(user)

      socket = event(socket, "open_shift", %{"opening_cash" => "0"})

      assert flash(socket, :error) =~ "already have an open shift"
      assert socket.assigns.shift.id == shift.id
    end
  end

  describe "holding a cart" do
    alias Zahlungs.HeldCarts

    setup do
      user = user_on_shift_fixture()
      product = product_fixture(price: Decimal.new("1000"), stock: 10)
      socket = CashierLive |> mount_live(user) |> event("add", %{"id" => product.id})
      %{user: user, product: product, socket: socket}
    end

    defp held_id(user), do: user |> HeldCarts.list() |> hd() |> Map.fetch!(:id)

    test "Tunda empties the cart and counts it", %{socket: socket} do
      socket = event(socket, "hold", %{"note" => "Bu Ani"})

      assert socket.assigns.cart == []
      assert flash(socket, :info) == "Keranjang ditunda."
      assert socket.assigns.held_count == 1
      assert html(socket) =~ "Ditunda (1)"
    end

    test "Tunda needs a cart", %{user: user} do
      socket = CashierLive |> mount_live(user) |> event("hold", %{"note" => ""})
      assert socket.assigns.held_count == 0
    end

    test "the list shows the note or the automatic label", %{socket: socket, product: product} do
      socket =
        socket
        |> event("hold", %{"note" => "Bu Ani"})
        |> event("add", %{"id" => product.id})
        |> event("hold", %{"note" => ""})
        |> event("toggle_held")

      rendered = html(socket)
      assert rendered =~ "Bu Ani"
      assert rendered =~ ~r/1 item · Rp 1\.000/
      assert rendered =~ "Lanjutkan"
    end

    test "Lanjutkan fills the cart at today's price", ctx do
      socket = event(ctx.socket, "hold", %{"note" => ""})
      {:ok, _} = Catalog.update_product(store_scope(), ctx.product, %{price: "1500"})

      socket = event(socket, "resume_held", %{"id" => held_id(ctx.user)})

      assert [%{product_id: id, quantity: 1, unit_price: price}] = socket.assigns.cart
      assert id == ctx.product.id
      assert Decimal.equal?(price, Decimal.new("1500"))
      assert socket.assigns.held_count == 0
    end

    test "Lanjutkan with a full cart holds the screen's cart first", ctx do
      other = product_fixture(price: Decimal.new("2000"), stock: 5)
      socket = event(ctx.socket, "hold", %{"note" => "A"})
      id = held_id(ctx.user)

      socket =
        socket
        |> event("add", %{"id" => other.id})
        |> event("resume_held", %{"id" => id})

      assert Enum.map(socket.assigns.cart, & &1.product_id) == [ctx.product.id]
      assert socket.assigns.held_count == 1

      assert {:ok, %{items: [%{product: %{id: other_id}}]}} =
               HeldCarts.resume(ctx.user, held_id(ctx.user))

      assert other_id == other.id
    end

    test "Lanjutkan with an empty cart holds nothing", ctx do
      socket = event(ctx.socket, "hold", %{"note" => ""})
      socket = event(socket, "resume_held", %{"id" => held_id(ctx.user)})
      assert socket.assigns.held_count == 0
    end

    test "a cart taken elsewhere says it is gone", ctx do
      socket = event(ctx.socket, "hold", %{"note" => ""})
      id = held_id(ctx.user)
      :ok = HeldCarts.delete(ctx.user, id)

      socket = event(socket, "resume_held", %{"id" => id})
      assert flash(socket, :error) == "Sudah dilanjutkan atau dihapus di kasir lain."
      assert socket.assigns.cart == []
    end

    test "adjusted items are told", ctx do
      socket =
        Enum.reduce(1..4, ctx.socket, fn _, s -> event(s, "inc", %{"id" => ctx.product.id}) end)

      socket = event(socket, "hold", %{"note" => ""})
      {:ok, _} = Catalog.update_product(store_scope(), ctx.product, %{stock: 3})

      socket = event(socket, "resume_held", %{"id" => held_id(ctx.user)})
      assert flash(socket, :info) == "1 barang disesuaikan dengan stok."
      assert [%{quantity: 3}] = socket.assigns.cart
    end

    test "a discount that no longer fits keeps Complete Sale disabled", ctx do
      socket =
        ctx.socket
        |> event("inc", %{"id" => ctx.product.id})
        |> event("payment", %{"discount" => "1500", "tax" => "", "amount_paid" => ""})
        |> event("hold", %{"note" => ""})

      {:ok, _} = Catalog.update_product(store_scope(), ctx.product, %{stock: 1})
      socket = event(socket, "resume_held", %{"id" => held_id(ctx.user)})

      assert socket.assigns.discount == "1500"
      refute socket.assigns.can_checkout
      assert socket.assigns.amount_error
    end

    test "a resumed discount and tax keep their size when the form is sent again", ctx do
      {:ok, _} = Catalog.update_product(store_scope(), ctx.product, %{price: "500000"})

      socket =
        CashierLive
        |> mount_live(ctx.user)
        |> event("add", %{"id" => ctx.product.id})
        |> event("payment", %{"discount" => "150.000", "tax" => "1.500,50"})
        |> event("hold", %{"note" => ""})

      assert {socket.assigns.discount, socket.assigns.tax} == {"", ""}

      socket = event(socket, "resume_held", %{"id" => held_id(ctx.user)})
      rendered = html(socket)
      assert input(rendered, "discount") =~ ~s(value="150.000")
      assert input(rendered, "tax") =~ ~s(value="1.500,50")

      # The browser sends back what the fields show.
      resent = event(socket, "payment", %{"discount" => "150.000", "tax" => "1.500,50"})

      for s <- [socket, resent] do
        assert Decimal.equal?(s.assigns.total, Decimal.new("351500.50"))
      end
    end

    test "Hapus removes a held cart", ctx do
      socket = event(ctx.socket, "hold", %{"note" => ""})
      socket = event(socket, "delete_held", %{"id" => held_id(ctx.user)})
      assert socket.assigns.held_count == 0
    end

    test "the close-shift dialog warns about held carts", %{socket: socket} do
      rendered = socket |> event("hold", %{"note" => ""}) |> event("toggle_close") |> html()
      assert rendered =~ "Ada 1 keranjang tertunda di toko ini. Keranjang tetap tersimpan."
    end

    test "a swap whose cart is gone keeps the screen's cart and holds nothing", ctx do
      socket = event(ctx.socket, "hold", %{"note" => ""})
      id = held_id(ctx.user)
      :ok = HeldCarts.delete(ctx.user, id)

      socket =
        socket
        |> event("add", %{"id" => ctx.product.id})
        |> event("resume_held", %{"id" => id})

      assert flash(socket, :error) == "Sudah dilanjutkan atau dihapus di kasir lain."
      assert [%{product_id: product_id}] = socket.assigns.cart
      assert product_id == ctx.product.id
      assert socket.assigns.held_count == 0
    end

    test "a cart that comes back empty brings no discount along", ctx do
      socket =
        ctx.socket
        |> event("payment", %{"discount" => "500", "tax" => "100", "amount_paid" => ""})
        |> event("hold", %{"note" => ""})

      {:ok, _} = Catalog.delete_product(ctx.product)
      socket = event(socket, "resume_held", %{"id" => held_id(ctx.user)})

      assert socket.assigns.cart == []
      assert {socket.assigns.discount, socket.assigns.tax} == {"", ""}
      assert flash(socket, :info) == "Keranjang kembali kosong: barangnya sudah tidak dijual."
    end

    test "a cart held on another tablet shows up", ctx do
      other = CashierLive |> mount_live(ctx.user)
      event(ctx.socket, "hold", %{"note" => ""})

      store_id = Shifts.current_shift(ctx.user).store_id
      other = info(other, {:held_carts_changed, store_id})
      assert other.assigns.held_count == 1
    end

    test "opening a shift shows the store's held carts", %{socket: socket} do
      event(socket, "hold", %{"note" => ""})

      socket =
        CashierLive
        |> mount_live(user_fixture())
        |> event("open_shift", %{"opening_cash" => "0"})

      assert socket.assigns.held_count == 1
    end

    test "held_age/2 says how long ago" do
      now = ~N[2026-10-30 12:00:00]
      assert CashierLive.held_age(~N[2026-10-30 11:59:30], now) == "baru saja"
      assert CashierLive.held_age(~N[2026-10-30 11:55:00], now) == "5 menit lalu"
      assert CashierLive.held_age(~N[2026-10-30 09:00:00], now) == "3 jam lalu"
      assert CashierLive.held_age(~N[2026-10-28 12:00:00], now) == "2 hari lalu"
    end
  end

  describe "building the cart" do
    setup do
      user = user_on_shift_fixture()
      product = product_fixture(price: Decimal.new("1000"), stock: 3)
      %{user: user, product: product, socket: mount_live(CashierLive, user)}
    end

    test "scanning a SKU adds the product and beeps; scanning again raises the quantity",
         %{socket: socket, product: product} do
      socket = event(socket, "scan", %{"q" => " #{product.sku} "})

      assert [%{product_id: id, quantity: 1}] = socket.assigns.cart
      assert id == product.id
      assert pushed_events(socket) == [{"beep", %{type: "ok"}}]
      assert socket.assigns.search == ""

      socket = event(socket, "scan", %{"q" => product.sku})

      assert [%{quantity: 2}] = socket.assigns.cart
      assert Decimal.equal?(socket.assigns.subtotal, Decimal.new("2000"))
      assert html(socket) =~ product.name
    end

    test "scanning an unknown code changes nothing and beeps an error", %{socket: socket} do
      socket =
        event(socket, "scan", %{"q" => "NO-SUCH-CODE-#{System.unique_integer([:positive])}"})

      assert socket.assigns.cart == []
      assert flash(socket, :error) =~ "No product found"
      assert pushed_events(socket) == [{"beep", %{type: "error"}}]
    end

    test "scanning an out-of-stock product is refused", %{socket: socket} do
      empty = product_fixture(stock: 0)
      socket = event(socket, "scan", %{"q" => empty.sku})

      assert socket.assigns.cart == []
      assert flash(socket, :error) == "Product is out of stock."
    end

    test "search lists matching products and add puts one in the cart",
         %{socket: socket, product: product} do
      socket = event(socket, "search", %{"q" => product.name})
      assert Enum.map(socket.assigns.results, & &1.id) == [product.id]

      # JS.push sends the id as an integer, a form would send a string.
      socket =
        socket |> event("add", %{"id" => product.id}) |> event("add", %{"id" => "#{product.id}"})

      assert [%{quantity: 2}] = socket.assigns.cart

      # A blank search goes back to the product tiles, not to an empty list.
      blank = event(socket, "search", %{"q" => "  "})
      assert blank.assigns.search == "  "
      assert blank.assigns.results != []
    end

    test "quantity is capped at the stock on hand, and decreasing below 1 removes the line",
         %{socket: socket, product: product} do
      id = product.id
      socket = event(socket, "scan", %{"q" => product.sku})

      socket = Enum.reduce(1..5, socket, fn _, socket -> event(socket, "inc", %{"id" => id}) end)
      assert [%{quantity: 3}] = socket.assigns.cart

      socket = socket |> event("dec", %{"id" => id}) |> event("dec", %{"id" => id})
      assert [%{quantity: 1}] = socket.assigns.cart

      assert event(socket, "dec", %{"id" => id}).assigns.cart == []
      assert event(socket, "remove", %{"id" => id}).assigns.cart == []
    end
  end

  describe "coffee shop mode" do
    setup do
      coffee = store_fixture(%{business_type: "coffee"})
      label = "Kopi #{System.unique_integer([:positive])}"

      menu =
        product_fixture(%{
          kind: "menu",
          name: "#{label} Es kopi",
          image_url: "https://contoh.id/es-kopi.png"
        })

      plain_menu = product_fixture(%{kind: "menu", name: "#{label} Americano"})

      goods =
        product_fixture(%{
          name: "#{label} Air mineral",
          stock: 0,
          barcode: "899#{System.unique_integer([:positive])}"
        })

      {:ok, _} = Catalog.update_product(store_scope(coffee), goods, %{stock: 24})
      sold_out = product_fixture(%{name: "#{label} Teh botol", stock: 0})

      %{
        coffee: coffee,
        label: label,
        menu: menu,
        plain_menu: plain_menu,
        goods: goods,
        sold_out: sold_out
      }
    end

    defp coffee_socket(ctx) do
      cashier = user_on_shift_fixture(%{store_id: ctx.coffee.id})
      CashierLive |> mount_live(cashier) |> event("search", %{"q" => ctx.label})
    end

    defp result_ids(socket), do: Enum.map(socket.assigns.results, & &1.id)

    test "a retail store never lists menu items, and a scanned menu SKU is refused", ctx do
      socket =
        CashierLive |> mount_live(user_on_shift_fixture()) |> event("search", %{"q" => ctx.label})

      refute ctx.menu.id in result_ids(socket)

      socket = event(socket, "scan", %{"q" => ctx.menu.sku})
      assert flash(socket, :error) == "Produk ini hanya dijual di kedai."
      assert socket.assigns.cart == []
    end

    test "a coffee store lists menu and goods, sold-out goods as Habis", ctx do
      socket = coffee_socket(ctx)
      ids = result_ids(socket)

      assert ctx.menu.id in ids and ctx.plain_menu.id in ids
      assert ctx.goods.id in ids and ctx.sold_out.id in ids

      html = html(socket)

      [sold_out_tile] =
        Regex.run(~r/<button[^>]*>(?:(?!<\/button>).)*#{ctx.label} Teh botol.*?<\/button>/s, html)

      assert sold_out_tile =~ "Habis"
      assert sold_out_tile =~ "disabled"

      [menu_tile] =
        Regex.run(~r/<button[^>]*>(?:(?!<\/button>).)*#{ctx.label} Es kopi.*?<\/button>/s, html)

      assert menu_tile =~ ~s(src="https://contoh.id/es-kopi.png")
      refute menu_tile =~ "Stok"

      [plain_tile] =
        Regex.run(~r/<button[^>]*>(?:(?!<\/button>).)*#{ctx.label} Americano.*?<\/button>/s, html)

      assert plain_tile =~ "<svg"

      [goods_tile] =
        Regex.run(
          ~r/<button[^>]*>(?:(?!<\/button>).)*#{ctx.label} Air mineral.*?<\/button>/s,
          html
        )

      assert goods_tile =~ "Stok 24"
    end

    test "sold-out goods come last and say Habis at full contrast", ctx do
      socket = coffee_socket(ctx)
      assert List.last(result_ids(socket)) == ctx.sold_out.id

      [tile] =
        Regex.run(
          ~r/<button[^>]*>(?:(?!<\/button>).)*#{ctx.label} Teh botol.*?<\/button>/s,
          html(socket)
        )

      # Only the photo is dimmed, never the words.
      [button] = Regex.run(~r/<button[^>]*>/, tile)
      # .md-state dims a disabled button as a whole; the tile opts out.
      assert button =~ "disabled:!opacity-100"
      assert tile =~ "Habis"
    end

    test "the coffee search asks for a menu, not for a barcode", ctx do
      html = html(coffee_socket(ctx))
      assert html =~ ~s(placeholder="Cari menu")
      refute html =~ "Scan barcode or search"
      refute html =~ "a barcode scanner types the code"
    end

    test "a sold-out goods tile adds nothing", ctx do
      socket = ctx |> coffee_socket() |> event("add", %{"id" => ctx.sold_out.id})
      assert socket.assigns.cart == []
    end

    test "no camera in a coffee store, but a scanned barcode still adds goods", ctx do
      socket = coffee_socket(ctx)
      html = html(socket)

      refute html =~ "toggle_camera"
      refute html =~ "Point the camera at a barcode."

      socket = event(socket, "scan", %{"q" => ctx.goods.barcode})
      assert [%{product_id: id}] = socket.assigns.cart
      assert id == ctx.goods.id
    end

    test "a menu line stops at 999", ctx do
      socket = coffee_socket(ctx)

      socket =
        Enum.reduce(1..1000, socket, fn _, socket ->
          event(socket, "add", %{"id" => ctx.menu.id})
        end)

      assert [%{quantity: 999}] = socket.assigns.cart
    end

    test "the mode follows the open shift's store, not the navbar", ctx do
      admin = admin_on_shift_in(ctx.coffee)
      retail = default_store()

      socket =
        CashierLive
        |> mount_live(admin, store: retail.id)
        |> event("search", %{"q" => ctx.label})

      assert ctx.menu.id in result_ids(socket)
      refute html(socket) =~ "toggle_camera"
    end

    test "a sale refused for a menu item says so", ctx do
      socket = coffee_socket(ctx) |> event("add", %{"id" => ctx.menu.id})

      # The store turned retail behind the screen's back (update_store refuses
      # this with a shift open; the sale must refuse it on its own too).
      import Ecto.Query

      Zahlungs.Repo.update_all(
        from(s in Zahlungs.Stores.Store, where: s.id == ^ctx.coffee.id),
        set: [business_type: "retail"]
      )

      socket = socket |> event("set_amount_paid", %{"value" => "100000"}) |> checkout()
      assert flash(socket, :error) == "#{ctx.menu.name} hanya dijual di kedai."
    end
  end

  defp admin_on_shift_in(store) do
    {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(%{store_id: store.id}), "admin")
    {:ok, _} = Shifts.open_shift(Zahlungs.Scope.for_user(admin, store.id), 0)
    admin
  end

  describe "product tiles" do
    setup do
      user = user_on_shift_fixture()
      category = category_fixture()
      label = "Tile #{System.unique_integer([:positive])}"

      in_stock =
        product_fixture(name: "#{label} A", stock: 5, category_id: category.id)

      sold_out = product_fixture(name: "#{label} B", stock: 0, category_id: category.id)
      elsewhere = product_fixture(name: "#{label} C", stock: 5)

      %{
        user: user,
        category: category,
        label: label,
        in_stock: in_stock,
        sold_out: sold_out,
        elsewhere: elsewhere,
        socket: mount_live(CashierLive, user)
      }
    end

    test "are shown without searching: in-stock products only, at most 24", %{socket: socket} do
      assert socket.assigns.results != []
      assert length(socket.assigns.results) <= 24
      assert Enum.all?(socket.assigns.results, &(&1.stock > 0 and &1.active))
    end

    test "a category chip narrows the tiles, and clearing it widens them again", ctx do
      socket = event(ctx.socket, "set_category", %{"id" => ctx.category.id})

      assert Enum.map(socket.assigns.results, & &1.id) == [ctx.in_stock.id]
      assert html(socket) =~ ctx.in_stock.name
      refute html(socket) =~ ctx.sold_out.name

      socket = event(socket, "set_category", %{"id" => ""})
      assert socket.assigns.category_id == nil
    end

    test "search and category combine", ctx do
      socket = event(ctx.socket, "search", %{"q" => ctx.label})

      assert Enum.sort(Enum.map(socket.assigns.results, & &1.id)) ==
               Enum.sort([ctx.in_stock.id, ctx.elsewhere.id])

      socket = event(socket, "set_category", %{"id" => "#{ctx.category.id}"})
      assert Enum.map(socket.assigns.results, & &1.id) == [ctx.in_stock.id]
    end

    test "tapping a tile adds the product to the cart", ctx do
      socket =
        ctx.socket
        |> event("set_category", %{"id" => ctx.category.id})
        |> event("add", %{"id" => ctx.in_stock.id})

      assert [%{product_id: id, quantity: 1}] = socket.assigns.cart
      assert id == ctx.in_stock.id
    end

    test "a product sold out by this sale leaves the tiles", ctx do
      last_one = product_fixture(name: "#{ctx.label} Last", price: Decimal.new("1000"), stock: 1)

      socket =
        ctx.socket
        |> event("search", %{"q" => last_one.name})
        |> event("add", %{"id" => last_one.id})
        |> event("set_amount_paid", %{"value" => "1000"})
        |> checkout()
        |> event("new_sale")
        |> event("search", %{"q" => last_one.name})

      assert socket.assigns.results == []
    end

    test "the cart panel can be opened and closed (portrait)", %{socket: socket} do
      refute socket.assigns.cart_open

      socket = event(socket, "toggle_cart")
      assert socket.assigns.cart_open

      refute event(socket, "toggle_cart").assigns.cart_open
    end
  end

  describe "payment methods" do
    import Zahlungs.CustomersFixtures

    setup do
      %{
        user: user_on_shift_fixture(),
        product: product_fixture(price: Decimal.new("1000"), stock: 9)
      }
    end

    # The cart's payment choices, as {value, disabled?}.
    defp choices(socket) do
      for [tag] <- Regex.scan(~r/<input[^>]*type="radio"[^>]*>/, html(socket)),
          [_, value] <- [Regex.run(~r/value="(\w+)"/, tag)],
          tag =~ "payment_method",
          do: {value, tag =~ ~r/\sdisabled/}
    end

    test "cash only: nothing to choose, and no Piutang", ctx do
      take_only([])
      socket = CashierLive |> mount_live(ctx.user)
      socket = event(socket, "scan", %{"q" => ctx.product.sku})

      assert choices(socket) == []
      refute html(socket) =~ "toggle_receivable"

      sold = socket |> event("set_amount_paid", %{"value" => "1000"}) |> checkout()
      assert sold.assigns.last_sale.payment_method == "cash"
    end

    test "a customer may still owe: the Piutang panel stays, with cash to repay", ctx do
      customer_fixture()
      take_only([])
      assert CashierLive |> mount_live(ctx.user) |> html() =~ "toggle_receivable"
    end

    test "every method that is on can be picked; a QRIS sale goes through", ctx do
      transfer_account_fixture()
      socket = CashierLive |> mount_live(ctx.user) |> event("scan", %{"q" => ctx.product.sku})

      assert choices(socket) ==
               for(m <- ~w(cash qris card transfer credit), do: {m, false})

      review =
        socket |> event("set_payment_method", %{"method" => "qris"}) |> event("review_checkout")

      assert review.assigns.confirming_sale
      sale = event(review, "confirm_checkout").assigns.last_sale
      assert {sale.payment_method, Decimal.to_integer(sale.amount_paid)} == {"qris", 1000}
    end

    test "a method that is off can't be picked", ctx do
      take_only(["card"])
      socket = mount_live(CashierLive, ctx.user)

      for method <- ["qris", "credit", "gopay"],
          do:
            assert(
              event(socket, "set_payment_method", %{"method" => method}).assigns.payment_method ==
                "cash"
            )

      assert event(socket, "set_payment_method", %{"method" => "card"}).assigns.payment_method ==
               "card"
    end

    test "one transfer account is picked by itself and shown in the popup", ctx do
      account = transfer_account_fixture(%{account_number: "1234567890"})

      review =
        CashierLive
        |> mount_live(ctx.user)
        |> event("scan", %{"q" => ctx.product.sku})
        |> event("set_payment_method", %{"method" => "transfer"})
        |> event("review_checkout")

      assert review.assigns.confirming_sale
      popup = html(review)
      assert popup =~ "1234567890"
      assert popup =~ "Toko Contoh"
      assert popup =~ ~s(data-copy="1234567890")

      sale = event(review, "confirm_checkout").assigns.last_sale
      assert sale.transfer_account_id == account.id
      assert sale.transfer_to == "Bank Contoh 1234567890 a.n. Toko Contoh"
    end

    test "with two transfer accounts the cashier must pick one", ctx do
      transfer_account_fixture()
      other = transfer_account_fixture(%{bank_name: "Bank Lain", account_number: "9876543210"})

      socket =
        CashierLive
        |> mount_live(ctx.user)
        |> event("scan", %{"q" => ctx.product.sku})
        |> event("set_payment_method", %{"method" => "transfer"})

      refute socket.assigns.can_checkout
      assert html(socket) =~ "Bank Lain"
      assert html(socket) =~ "Bank Contoh"

      socket = event(socket, "set_transfer_account", %{"id" => other.id})
      assert socket.assigns.can_checkout

      sale = socket |> checkout() |> then(& &1.assigns.last_sale)
      assert sale.transfer_account_id == other.id
    end

    test "an account number corrected after the screen loaded: the popup shows the new one",
         ctx do
      account = transfer_account_fixture(%{account_number: "1234567890"})

      socket =
        CashierLive
        |> mount_live(ctx.user)
        |> event("scan", %{"q" => ctx.product.sku})
        |> event("set_payment_method", %{"method" => "transfer"})

      {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
      {:ok, _} = Zahlungs.TransferAccounts.update(admin, account, %{account_number: "1234567899"})

      review = event(socket, "review_checkout")
      assert html(review) =~ ~s(data-copy="1234567899")
      refute html(review) =~ ~s(data-copy="1234567890")
    end

    test "an account corrected while the popup is open: refused, the cart stays", ctx do
      account = transfer_account_fixture(%{account_number: "1234567890"})

      review =
        CashierLive
        |> mount_live(ctx.user)
        |> event("scan", %{"q" => ctx.product.sku})
        |> event("set_payment_method", %{"method" => "transfer"})
        |> event("review_checkout")

      {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
      {:ok, _} = Zahlungs.TransferAccounts.update(admin, account, %{account_number: "1234567899"})
      socket = event(review, "confirm_checkout")

      assert flash(socket, :error) ==
               "Rekening tujuan baru saja diubah. Periksa lagi sebelum bayar."

      assert is_nil(socket.assigns.last_sale)
      assert [%{quantity: 1}] = socket.assigns.cart
      assert html(socket) =~ "1234567899"
    end

    test "a transfer account turned off meanwhile: refused, the cart stays", ctx do
      account = transfer_account_fixture()
      transfer_account_fixture(%{bank_name: "Bank Lain", account_number: "9876543210"})

      review =
        CashierLive
        |> mount_live(ctx.user)
        |> event("scan", %{"q" => ctx.product.sku})
        |> event("set_payment_method", %{"method" => "transfer"})
        |> event("set_transfer_account", %{"id" => "#{account.id}"})
        |> event("review_checkout")

      {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
      {:ok, _} = Zahlungs.TransferAccounts.set_active(admin, account, false)
      socket = event(review, "confirm_checkout")

      [left] = socket.assigns.transfer_accounts

      # The lone account left is chosen by itself, and the message says so.
      assert flash(socket, :error) ==
               "Rekening tujuan tadi tidak aktif. Transfer sekarang ke " <>
                 Zahlungs.TransferAccounts.label(left) <> ". Periksa lagi sebelum bayar."

      assert socket.assigns.transfer_account_id == left.id
      assert is_nil(socket.assigns.last_sale)
      assert [%{quantity: 1}] = socket.assigns.cart
      assert left.bank_name == "Bank Lain"
    end

    test "turned off meanwhile with others left: the cashier picks again", ctx do
      account = transfer_account_fixture()
      transfer_account_fixture(%{bank_name: "Bank Lain"})
      transfer_account_fixture(%{bank_name: "Bank Lain"})

      review =
        CashierLive
        |> mount_live(ctx.user)
        |> event("scan", %{"q" => ctx.product.sku})
        |> event("set_payment_method", %{"method" => "transfer"})
        |> event("set_transfer_account", %{"id" => "#{account.id}"})
        |> event("review_checkout")

      {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
      {:ok, _} = Zahlungs.TransferAccounts.set_active(admin, account, false)
      socket = event(review, "confirm_checkout")

      assert flash(socket, :error) == "Rekening tujuan ini tidak aktif. Pilih yang lain."
      assert is_nil(socket.assigns.transfer_account_id)
    end

    test "an account id that isn't a number, or is far too big, changes nothing", ctx do
      account = transfer_account_fixture()
      transfer_account_fixture(%{bank_name: "Bank Lain"})

      socket =
        CashierLive
        |> mount_live(ctx.user)
        |> event("set_payment_method", %{"method" => "transfer"})
        |> event("set_transfer_account", %{"id" => "#{account.id}"})

      for id <- ["abc", "99999999999999999999999", 99_999_999_999_999_999_999_999] do
        assert event(socket, "set_transfer_account", %{"id" => id}).assigns.transfer_account_id ==
                 account.id
      end
    end

    test "turned off while the cashier was using it: refused, the cart stays", ctx do
      socket =
        CashierLive
        |> mount_live(ctx.user)
        |> event("scan", %{"q" => ctx.product.sku})
        |> event("set_payment_method", %{"method" => "qris"})
        |> event("review_checkout")

      take_only(["card"])
      socket = event(socket, "confirm_checkout")

      assert flash(socket, :error) == "Metode pembayaran ini tidak aktif. Pilih yang lain."
      assert is_nil(socket.assigns.last_sale)
      assert [%{quantity: 1}] = socket.assigns.cart
      assert socket.assigns.payment_method == "cash"
      assert choices(socket) == [{"cash", false}, {"card", false}]
    end
  end

  describe "md3" do
    setup do
      user = user_on_shift_fixture()
      product = product_fixture(price: Decimal.new("1000"), stock: 3)
      %{user: user, product: product, socket: mount_live(CashierLive, user)}
    end

    test "the camera button sits in the search bar", %{socket: socket} do
      html = html(socket)
      assert html =~ ~r/id="cashier-search".*aria-label="Scan with camera"/s
      refute html =~ "📷"
    end

    test "payment method is a segmented button; picking QRIS checks it", ctx do
      socket = event(ctx.socket, "add", %{"id" => ctx.product.id})
      assert html(socket) =~ ~s(role="radiogroup")

      html = socket |> event("set_payment_method", %{"method" => "qris"}) |> html()
      assert html =~ ~r/<input[^>]*value="qris"[^>]*checked/
    end

    test "the amount paid keeps its id and hook", %{socket: socket} do
      html = html(socket)

      assert html =~
               ~r/id="amount-paid"[^>]*phx-hook="CurrencyInput"|phx-hook="CurrencyInput"[^>]*id="amount-paid"/

      assert html =~
               ~r/id="amount-paid"[^>]*phx-update="ignore"|phx-update="ignore"[^>]*id="amount-paid"/
    end

    test "toggle_cart opens the bottom sheet; its scrim closes it", ctx do
      socket = event(ctx.socket, "add", %{"id" => ctx.product.id})
      refute html(socket) =~ "bg-black/30"

      socket = event(socket, "toggle_cart")

      assert html(socket) =~
               ~r/bg-black\/30[^>]*phx-click="toggle_cart"|phx-click="toggle_cart"[^>]*bg-black\/30/

      assert html(socket) =~ "rounded-t-md3-xl"

      refute socket |> event("toggle_cart") |> html() =~ "bg-black/30"
    end

    test "an empty cart keeps Bayar disabled", %{socket: socket} do
      assert html(socket) =~
               ~r/<button[^>]*phx-click="toggle_cart"[^>]*disabled[^>]*>\s*Bayar|<button[^>]*disabled[^>]*phx-click="toggle_cart"[^>]*>\s*Bayar/
    end

    test "the screen is MD3 and not in capitals", %{socket: socket} do
      html = html(socket)
      assert html =~ ~s(class="md3)
      refute html =~ "uppercase"
      refute html =~ "btn-primary"
    end
  end

  describe "quick cash" do
    setup do
      user = user_on_shift_fixture()
      product = product_fixture(price: Decimal.new("1000"), stock: 10)

      socket =
        CashierLive
        |> mount_live(user)
        |> event("scan", %{"q" => product.sku})
        |> event("scan", %{"q" => product.sku})

      %{socket: socket}
    end

    test "exact amount fills in the total and enables checkout", %{socket: socket} do
      socket = event(socket, "quick_cash", %{"amount" => "exact"})

      assert socket.assigns.amount_paid == "2000"
      assert socket.assigns.can_checkout
      assert Decimal.equal?(socket.assigns.change_due, Decimal.new("0"))
      assert pushed_events(socket) == [{"set_amount_paid_input", %{value: "2000"}}]
    end

    test "a denomination sets the amount paid and shows the change", %{socket: socket} do
      socket = event(socket, "quick_cash", %{"amount" => 50_000})

      assert socket.assigns.amount_paid == "50000"
      assert Decimal.equal?(socket.assigns.change_due, Decimal.new("48000"))
      assert socket.assigns.can_checkout
    end

    test "exact amount rounds a fractional total up to whole rupiah", %{socket: socket} do
      socket =
        socket
        |> event("payment", %{"discount" => "0,5", "tax" => ""})
        |> event("quick_cash", %{"amount" => "exact"})

      assert socket.assigns.amount_paid == "2000"
      assert socket.assigns.can_checkout
    end

    test "offers exact cash and only denominations that cover the total", %{socket: socket} do
      rendered = html(socket)

      assert rendered =~ "Uang pas"
      assert rendered =~ "5.000"
      assert rendered =~ "100.000"
      refute rendered =~ ~s(data-quick-cash="1000")
    end
  end

  describe "payment" do
    setup do
      user = user_on_shift_fixture()
      product = product_fixture(price: Decimal.new("1000"), stock: 10)

      socket =
        CashierLive
        |> mount_live(user)
        |> event("scan", %{"q" => product.sku})
        |> event("scan", %{"q" => product.sku})

      %{user: user, product: product, socket: socket}
    end

    test "checkout is disabled until the cash covers the total", %{socket: socket} do
      refute socket.assigns.can_checkout

      socket = event(socket, "set_amount_paid", %{"value" => "1999"})
      refute socket.assigns.can_checkout

      socket = event(socket, "set_amount_paid", %{"value" => "5000"})
      assert socket.assigns.can_checkout
      assert Decimal.equal?(socket.assigns.change_due, Decimal.new("3000"))
    end

    test "discount and tax feed the total", %{socket: socket} do
      socket = event(socket, "payment", %{"discount" => "500", "tax" => "200"})

      assert Decimal.equal?(socket.assigns.total, Decimal.new("1700"))
      assert is_nil(socket.assigns.amount_error)
    end

    test "discount and tax are text fields the MoneyInput hook formats", %{socket: socket} do
      rendered =
        socket |> event("payment", %{"discount" => "1500", "tax" => "1.000"}) |> html()

      for {name, value} <- [{"discount", "1.500"}, {"tax", "1.000"}] do
        tag = input(rendered, name)
        assert tag =~ ~s(type="text")
        assert tag =~ ~s(phx-hook="MoneyInput")
        assert tag =~ ~s(value="#{value}")
        # The server empties and refills these, so they can't be ignored.
        refute tag =~ "phx-update"
      end
    end

    test "the amount paid stays when the discount or tax changes after it", %{socket: socket} do
      socket =
        socket
        |> event("set_amount_paid", %{"value" => "5000"})
        |> event("payment", %{"discount" => "500", "tax" => ""})
        |> event("payment", %{"discount" => "500", "tax" => "200"})

      # The form sends only discount and tax; the paid amount is its own field.
      assert socket.assigns.amount_paid == "5000"

      assert Decimal.equal?(
               socket.assigns.change_due,
               Decimal.sub(5000, socket.assigns.total)
             )

      assert socket.assigns.can_checkout
    end

    test "a negative or oversized discount, or a negative tax, blocks checkout with a reason",
         %{socket: socket} do
      socket = event(socket, "set_amount_paid", %{"value" => "100000"})

      for {params, message} <- [
            {%{"discount" => "-500", "tax" => ""}, "Diskon tidak boleh negatif."},
            {%{"discount" => "2001", "tax" => ""}, "Diskon tidak boleh melebihi subtotal."},
            {%{"discount" => "", "tax" => "-1"}, "Pajak tidak boleh negatif."}
          ] do
        socket = event(socket, "payment", params)

        refute socket.assigns.can_checkout
        assert socket.assigns.amount_error == message
        assert html(socket) =~ message
      end
    end

    test "the server refuses an invalid discount even if the client sends checkout anyway",
         %{socket: socket, product: product} do
      socket =
        socket
        |> event("set_amount_paid", %{"value" => "100000"})
        |> event("payment", %{"discount" => "-500", "tax" => ""})
        |> checkout()

      assert flash(socket, :error) == "Diskon tidak boleh negatif."
      assert is_nil(socket.assigns.last_sale)
      assert stock_of(product) == 10
    end
  end

  describe "checkout" do
    setup do
      user = user_on_shift_fixture()
      product = product_fixture(price: Decimal.new("1000"), stock: 10)

      socket =
        CashierLive
        |> mount_live(user)
        |> event("scan", %{"q" => product.sku})
        |> event("scan", %{"q" => product.sku})
        |> event("payment", %{"discount" => "500", "tax" => ""})
        |> event("set_amount_paid", %{"value" => "2000"})

      %{user: user, product: product, socket: socket}
    end

    test "records the sale on the open shift, decrements stock and shows the receipt",
         %{socket: socket, user: user, product: product} do
      socket = checkout(socket)

      sale = socket.assigns.last_sale
      assert flash(socket, :info) == "Sale #{sale.code} completed."
      assert pushed_events(socket) == [{"reset_amount_paid", %{}}]

      assert sale.user_id == user.id
      assert sale.shift_id == Shifts.current_shift(user).id
      assert Decimal.equal?(sale.total, Decimal.new("1500"))
      assert Decimal.equal?(sale.change_due, Decimal.new("500"))
      assert [%{quantity: 2}] = sale.items
      assert stock_of(product) == 8

      # The cart is cleared for the next customer, the receipt stays up.
      assert socket.assigns.cart == []
      assert socket.assigns.discount == ""
      assert html(socket) =~ sale.code

      socket = event(socket, "new_sale")
      assert is_nil(socket.assigns.last_sale)
    end

    test "a discount and tax typed with or without thousands dots are stored in full",
         %{user: user} do
      product = product_fixture(price: Decimal.new("500000"), stock: 10)

      for {discount, tax} <- [{"150.000", "50.000"}, {"150000", "50000"}] do
        socket =
          CashierLive
          |> mount_live(user)
          |> event("scan", %{"q" => product.sku})
          |> event("payment", %{"discount" => discount, "tax" => tax})
          |> event("set_amount_paid", %{"value" => "500000"})

        assert Decimal.equal?(socket.assigns.total, Decimal.new("400000"))
        assert Decimal.equal?(socket.assigns.change_due, Decimal.new("100000"))

        sale = Sales.get_sale!(store_scope(), checkout(socket).assigns.last_sale.id)
        assert Decimal.equal?(sale.discount, Decimal.new("150000"))
        assert Decimal.equal?(sale.tax, Decimal.new("50000"))
        assert Decimal.equal?(sale.total, Decimal.new("400000"))
      end
    end

    test "asks first: nothing is sold until it is confirmed", %{
      socket: socket,
      product: product
    } do
      assert html(socket) =~ ~s(phx-click="review_checkout")

      socket = event(socket, "review_checkout")

      assert socket.assigns.confirming_sale
      assert is_nil(socket.assigns.last_sale)
      assert stock_of(product) == 10

      [_, popup] = String.split(html(socket), ~s(id="confirm-sale-content"), parts: 2)
      assert popup =~ "Konfirmasi penjualan"
      assert popup =~ product.name
      assert popup =~ "Rp 1.500<"
      assert popup =~ "Tunai"
      assert popup =~ "Rp 2.000<"
      assert popup =~ "Rp 500<"
      assert popup =~ ~r/cancel_checkout.*Ya, selesaikan/s

      socket = event(socket, "confirm_checkout")

      assert socket.assigns.last_sale
      refute socket.assigns.confirming_sale
      assert stock_of(product) == 8
    end

    test "Batal sells nothing and keeps the cart and the money typed", %{
      socket: socket,
      product: product
    } do
      socket = socket |> event("review_checkout") |> event("cancel_checkout")

      refute socket.assigns.confirming_sale
      assert is_nil(socket.assigns.last_sale)
      assert [_] = socket.assigns.cart
      assert socket.assigns.amount_paid == "2000"
      assert stock_of(product) == 10
    end

    test "a second click sells only once", %{socket: socket, product: product} do
      socket = socket |> checkout() |> event("confirm_checkout")

      assert stock_of(product) == 8
      assert socket.assigns.last_sale
    end

    test "confirming without the popup sells nothing", %{socket: socket, product: product} do
      socket = event(socket, "confirm_checkout")

      assert is_nil(socket.assigns.last_sale)
      assert stock_of(product) == 10
    end

    test "is refused when the cash no longer covers the total", %{
      socket: socket,
      product: product
    } do
      socket = socket |> event("set_amount_paid", %{"value" => "1000"}) |> checkout()

      assert flash(socket, :error) == "Amount paid is less than the total."
      assert [_] = socket.assigns.cart
      assert stock_of(product) == 10
    end

    test "is refused when the stock ran out after the item was added",
         %{socket: socket, product: product} do
      {:ok, _} = Catalog.update_product(store_scope(), product, %{stock: 1})

      socket = checkout(socket)

      assert flash(socket, :error) == "Insufficient stock for #{product.name}."
      assert is_nil(socket.assigns.last_sale)
      assert stock_of(product) == 1
    end

    test "is refused when the shift was closed from another tab, and the screen catches up",
         %{socket: socket, user: user, product: product} do
      {:ok, _} = Shifts.close_shift(socket.assigns.shift, "0")

      socket = checkout(socket)

      assert flash(socket, :error) == "Shift belum dibuka atau sudah ditutup."
      assert is_nil(socket.assigns.shift)
      assert html(socket) =~ "Open shift"

      assert Sales.list_sales(store_scope(), limit: 1000) |> Enum.filter(&(&1.user_id == user.id)) ==
               []

      assert stock_of(product) == 10
    end
  end

  describe "md3 dialogs" do
    setup do
      user = user_on_shift_fixture()
      product = product_fixture(price: Decimal.new("1000"), stock: 10)

      socket =
        CashierLive
        |> mount_live(user)
        |> event("scan", %{"q" => product.sku})
        |> event("set_amount_paid", %{"value" => "1000"})

      %{socket: socket}
    end

    test "confirm sale: Batal comes first, inside the dialog content", %{socket: socket} do
      html = socket |> event("review_checkout") |> html()
      assert html =~ ~r/id="confirm-sale-content".*cancel_checkout.*Ya, selesaikan/s
      assert html =~ "rounded-md3-xl"
    end

    test "receipt: actions at the bottom, New Transaction filled", %{socket: socket} do
      html = socket |> event("review_checkout") |> event("confirm_checkout") |> html()
      assert html =~ ~r/id="receipt-modal-content".*Print receipt.*New Transaction/s

      assert html =~
               ~r/bg-primary[^"]*"[^>]*phx-click="new_sale"|phx-click="new_sale"[^>]*bg-primary/
    end

    test "close shift: the button is the danger variant", %{socket: socket} do
      html = socket |> event("toggle_close") |> html()
      assert html =~ ~r/id="close-shift-modal-content"/
      assert html =~ ~r/bg-error[^>]*>\s*Close shift/
    end

    test "movement: the amount keeps its id and hook", %{socket: socket} do
      html = socket |> event("toggle_movement") |> html()
      assert html =~ ~r/id="movement-modal-content"/

      assert html =~
               ~r/id="movement-amount-input"[^>]*phx-hook="MoneyInput"|phx-hook="MoneyInput"[^>]*id="movement-amount-input"/

      assert html =~ ~s(<select name="category")
    end
  end

  describe "cash movements and closing the shift" do
    setup do
      user = user_fixture()
      shift = shift_fixture(user, "100000")
      %{user: user, shift: shift, socket: mount_live(CashierLive, user)}
    end

    test "records a cash movement and lists it", %{socket: socket, shift: shift} do
      socket =
        socket
        |> event("toggle_movement")
        |> event("save_movement", %{
          "category" => "expense",
          "amount" => "5.000",
          "note" => "beli plastik",
          "supplier_id" => ""
        })

      assert flash(socket, :info) == "Gerakan kas dicatat."
      refute socket.assigns.movement_open
      assert [%{category: "expense", direction: "out"} = movement] = socket.assigns.movements
      assert Decimal.equal?(movement.amount, Decimal.new("5000"))
      assert Decimal.equal?(Shifts.expected_cash(shift), Decimal.new("95000"))
    end

    test "a consignment payment without a supplier is rejected", %{socket: socket} do
      socket =
        event(socket, "save_movement", %{
          "category" => "consignment_payment",
          "amount" => "1000",
          "note" => "",
          "supplier_id" => ""
        })

      assert flash(socket, :error) =~ "Gagal mencatat"
      assert socket.assigns.movements == []
    end

    test "closing shows the reconciliation and reports the variance",
         %{socket: socket, user: user, shift: shift} do
      product = product_fixture(price: Decimal.new("1000"), stock: 10)

      {:ok, _} =
        Sales.create_sale(user, [%{product_id: product.id, quantity: 2}], %{amount_paid: "2000"})

      socket = event(socket, "toggle_close")
      assert Decimal.equal?(socket.assigns.summary.expected_cash, Decimal.new("102000"))
      assert html(socket) =~ "Expected cash"

      socket = event(socket, "close_shift", %{"counted_cash" => "101500", "note" => "kurang 500"})

      assert flash(socket, :info) =~ "Shift closed. Variance:"
      assert is_nil(socket.assigns.shift)
      assert is_nil(Shifts.current_shift(user))

      closed = Shifts.get_shift!(store_scope(), shift.id)
      assert closed.status == "closed"
      assert Decimal.equal?(closed.variance, Decimal.new("-500"))
      assert html(socket) =~ "Open shift"
    end

    test "counted cash typed with or without thousands dots is stored in full" do
      for counted <- ["150.000", "150000"] do
        user = user_fixture()
        shift = shift_fixture(user, "100000")

        socket =
          CashierLive
          |> mount_live(user)
          |> event("toggle_close")
          |> event("close_change", %{"counted_cash" => counted, "note" => ""})

        rendered = html(socket)
        assert rendered =~ ~r/text-green-600">\s*Rp 50\.000\s*</
        tag = input(rendered, "counted_cash")
        assert tag =~ ~s(type="text")
        assert tag =~ ~s(phx-hook="MoneyInput")
        assert tag =~ ~s(value="150.000")

        event(socket, "close_shift", %{"counted_cash" => counted, "note" => ""})

        closed = Shifts.get_shift!(store_scope(), shift.id)
        assert Decimal.equal?(closed.counted_cash, Decimal.new("150000"))
        assert Decimal.equal?(closed.variance, Decimal.new("50000"))
      end
    end

    test "blank, negative or unclear counted cash doesn't close the shift", ctx do
      socket = event(ctx.socket, "toggle_close")

      for {counted, message} <- [
            {"", "Could not close the shift."},
            {" ", "Could not close the shift."},
            {"-", "Uang di laci: tulis seperti 1.500.000."},
            {"-5.000", "Uang di laci: isi tanpa tanda minus."},
            {"1500000.00", "Uang di laci: tulis seperti 1.500.000."},
            {"1,500,000", "Uang di laci: tulis seperti 1.500.000."}
          ] do
        refused = event(socket, "close_shift", %{"counted_cash" => counted, "note" => ""})
        assert flash(refused, :error) == message
        assert Shifts.current_shift(ctx.user)
      end
    end

    test "an unclear counted cash is told while typing, and stays as typed", %{socket: socket} do
      change = &event(&1, "close_change", %{"counted_cash" => &2, "note" => ""})
      socket = socket |> event("toggle_close") |> change.("1500000.00")
      assert html(socket) =~ "tulis seperti 1.500.000"
      assert socket |> html() |> input("counted_cash") =~ ~s(value="1500000.00")

      socket = change.(socket, "1.500.000,00")
      refute html(socket) =~ "tulis seperti"
      assert html(socket) =~ "Rp 1.400.000"
    end

    test "an unclear amount is refused, not read as another", %{socket: socket, shift: shift} do
      movement = %{"category" => "expense", "note" => "", "supplier_id" => ""}
      socket = event(socket, "toggle_movement")

      refused = event(socket, "save_movement", Map.put(movement, "amount", "5000.00"))
      assert flash(refused, :error) == "Jumlah: tulis seperti 1.500.000."
      assert refused.assigns.movement_open
      assert Decimal.equal?(Shifts.expected_cash(shift), 100_000)

      event(socket, "save_movement", Map.put(movement, "amount", "5.000,00"))
      assert Decimal.equal?(Shifts.expected_cash(shift), 95_000)
    end

    test "money fields leave unclear text for the server", %{socket: socket} do
      closing = socket |> event("toggle_close") |> html()
      assert input(closing, "counted_cash") =~ "data-strict"
      moving = socket |> event("toggle_movement") |> html()
      assert input(moving, "amount") =~ "data-strict"
      before = CashierLive |> mount_live(user_fixture()) |> html()
      assert input(before, "opening_cash") =~ "data-strict"
    end

    test "an unclear opening cash opens no shift" do
      user = user_fixture()
      socket = mount_live(CashierLive, user)

      refused = event(socket, "open_shift", %{"opening_cash" => "100000.00"})
      assert flash(refused, :error) == "Modal awal: tulis seperti 1.500.000."
      refute Shifts.current_shift(user)

      event(socket, "open_shift", %{"opening_cash" => "100.000,00"})
      assert Decimal.equal?(Shifts.current_shift(user).opening_cash, 100_000)
    end

    test "an empty drawer is counted as 0", %{socket: socket, shift: shift} do
      event(socket, "close_shift", %{"counted_cash" => "0", "note" => ""})

      closed = Shifts.get_shift!(store_scope(), shift.id)
      assert Decimal.equal?(closed.counted_cash, Decimal.new("0"))
      assert Decimal.equal?(closed.variance, Decimal.new("-100000"))
    end

    test "closing a shift that was already closed elsewhere refreshes the screen",
         %{socket: socket, shift: shift} do
      {:ok, _} = Shifts.close_shift(shift, "100000")

      socket = event(socket, "close_shift", %{"counted_cash" => "1", "note" => ""})

      assert flash(socket, :error) == "Shift ini sudah ditutup."
      assert is_nil(socket.assigns.shift)

      assert Decimal.equal?(
               Shifts.get_shift!(store_scope(), shift.id).counted_cash,
               Decimal.new("100000")
             )
    end
  end

  describe "services when closing the shift" do
    setup do
      assign_account(default_store(), deposit_account_fixture())
      user = user_on_shift_fixture()
      %{user: user, socket: mount_live(CashierLive, user)}
    end

    test "the summary shows the service cash", %{socket: socket, user: user} do
      tx = service_fixture(user, service_product_fixture())
      {:ok, _} = Zahlungs.Services.mark_success(tx, user, nil)

      rendered = socket |> event("toggle_close") |> html()

      assert rendered =~ ~r{Layanan tunai</dt>\s*<dd>Rp 12\.000<}
    end

    test "closing waits for services still processing", %{socket: socket, user: user} do
      service_fixture(user, service_product_fixture())

      socket =
        socket
        |> event("toggle_close")
        |> event("close_shift", %{"counted_cash" => "12000", "note" => ""})

      assert flash(socket, :error) == "Selesaikan dulu 1 layanan yang masih diproses."
      assert html(socket) =~ ~s(href="/services")
      assert Shifts.current_shift(user)
    end
  end

  describe "selling on credit" do
    import Zahlungs.CustomersFixtures

    alias Zahlungs.Customers

    setup do
      user = user_on_shift_fixture()
      product = product_fixture(price: Decimal.new("40000"), stock: 10)
      customer = customer_fixture(%{credit_limit: "50000"})

      socket =
        CashierLive
        |> mount_live(user)
        |> event("add", %{"id" => product.id})
        |> event("set_payment_method", %{"method" => "credit"})

      %{user: user, product: product, customer: customer, socket: socket}
    end

    test "pick a customer and complete the sale on credit", ctx do
      socket =
        ctx.socket
        |> event("credit_search", %{"q" => ctx.customer.name})
        |> event("credit_pick", %{"id" => ctx.customer.id})
        |> event("credit_fields", %{
          "down_payment" => "5000",
          "due_date" => ctx.socket.assigns.due_date
        })

      assert socket.assigns.can_checkout
      assert html(socket) =~ ctx.customer.name

      [_, popup] =
        socket
        |> event("review_checkout")
        |> html()
        |> String.split(~s(id="confirm-sale-content"), parts: 2)

      assert popup =~ "Piutang"
      assert popup =~ ctx.customer.name
      assert popup =~ "Uang muka"
      assert popup =~ "Jadi utang"
      assert popup =~ "Jatuh tempo"

      socket = checkout(socket)

      assert %{payment_method: "credit", customer_id: customer_id} = socket.assigns.last_sale
      assert customer_id == ctx.customer.id
      assert Decimal.equal?(Customers.balance(ctx.customer), Decimal.new("35000"))
      assert html(socket) =~ "Sisa utang nota ini"
    end

    test "over the limit, the sale is refused", ctx do
      socket =
        ctx.socket
        |> event("inc", %{"id" => ctx.product.id})
        |> event("credit_pick", %{"id" => ctx.customer.id})

      refute socket.assigns.can_checkout
      assert html(socket) =~ "Melebihi limit piutang"

      socket = checkout(socket)
      assert flash(socket, :error) =~ "Melebihi limit piutang"
      assert socket.assigns.last_sale == nil
    end

    test "a new customer from the cashier gets no credit", ctx do
      name = "Pak Baru #{System.unique_integer([:positive])}"
      socket = event(ctx.socket, "credit_new", %{"name" => name, "phone" => "0813"})

      assert flash(socket, :info) == "Pelanggan ditambahkan. Limit piutang diatur admin."
      assert socket.assigns.credit_customer.name == name
      assert Decimal.equal?(socket.assigns.credit_customer.credit_limit, Decimal.new(0))
      refute socket.assigns.can_checkout
    end

    test "a repayment at the cashier", ctx do
      {:ok, _} =
        Sales.create_sale(ctx.user, [%{product_id: ctx.product.id, quantity: 1}], %{
          payment_method: "credit",
          customer_id: ctx.customer.id,
          due_date: Date.add(Zahlungs.LocalTime.today(default_store()), 30)
        })

      socket =
        CashierLive
        |> mount_live(ctx.user)
        |> event("toggle_receivable")
        |> event("receivable_search", %{"q" => ctx.customer.name})
        |> event("receivable_pick", %{"id" => ctx.customer.id})

      assert html(socket) =~ "Rp 40.000"

      refused =
        event(socket, "receive_payment", %{"amount" => "100.00", "payment_method" => "cash"})

      assert flash(refused, :error) == "Jumlah: tulis seperti 1.500.000."
      assert Decimal.equal?(Customers.balance(ctx.customer), Decimal.new("40000"))

      socket =
        event(socket, "receive_payment", %{
          "amount" => "10000",
          "payment_method" => "cash",
          "note" => ""
        })

      assert flash(socket, :info) == "Pelunasan Rp 10.000 diterima."
      assert Decimal.equal?(Customers.balance(ctx.customer), Decimal.new("30000"))
      assert socket.assigns.last_payment
      assert html(socket) =~ "/customer_payments/#{socket.assigns.last_payment.id}/receipt"

      socket =
        event(socket, "receive_payment", %{"amount" => "99999", "payment_method" => "cash"})

      assert flash(socket, :error) == "Melebihi sisa utang."
    end

    test "a repayment by transfer records its account", ctx do
      {:ok, _} =
        Sales.create_sale(ctx.user, [%{product_id: ctx.product.id, quantity: 1}], %{
          payment_method: "credit",
          customer_id: ctx.customer.id,
          due_date: Date.add(Zahlungs.LocalTime.today(default_store()), 30)
        })

      account = transfer_account_fixture(%{account_number: "1234567890"})

      socket =
        CashierLive
        |> mount_live(ctx.user)
        |> event("toggle_receivable")
        |> event("receivable_search", %{"q" => ctx.customer.name})
        |> event("receivable_pick", %{"id" => ctx.customer.id})

      refute html(socket) =~ ~s(name="transfer_account_id")

      socket = event(socket, "repayment_change", %{"payment_method" => "transfer"})
      assert html(socket) =~ ~s(name="transfer_account_id")
      assert html(socket) =~ ~s(data-copy="1234567890")

      socket = event(socket, "repayment_change", %{"payment_method" => "cash"})
      refute html(socket) =~ ~s(data-copy="1234567890")

      socket =
        event(socket, "receive_payment", %{
          "amount" => "10000",
          "payment_method" => "transfer",
          "transfer_account_id" => "#{account.id}",
          "note" => ""
        })

      assert flash(socket, :info) == "Pelunasan Rp 10.000 diterima."
      assert socket.assigns.last_payment.transfer_to == "Bank Contoh 1234567890 a.n. Toko Contoh"
    end

    test "a repayment refused for a method turned off also takes it off the cart", ctx do
      socket =
        CashierLive
        |> mount_live(ctx.user)
        |> event("set_payment_method", %{"method" => "qris"})
        |> event("toggle_receivable")
        |> event("receivable_search", %{"q" => ctx.customer.name})
        |> event("receivable_pick", %{"id" => ctx.customer.id})

      take_only(["credit"])

      socket =
        event(socket, "receive_payment", %{
          "amount" => "1000",
          "payment_method" => "qris",
          "note" => ""
        })

      assert flash(socket, :error) == "Metode pembayaran ini tidak aktif. Pilih yang lain."
      assert socket.assigns.payment_method == "cash"
    end
  end

  describe "minimum spend at the cashier" do
    import Zahlungs.PromotionsFixtures

    alias Zahlungs.Promotions

    @reminder "Belanja Rp 100.000 potong Rp 10.000: kurang Rp 8.000 lagi"

    # 92.000 of coffee, 16.000 of tea.
    setup do
      user = user_on_shift_fixture()
      coffee = product_fixture(name: "Kopi Contoh", price: Decimal.new("92000"), stock: 10)
      tea = product_fixture(name: "Teh Contoh", price: Decimal.new("16000"), stock: 10)
      promotion = spend_fixture("100000", "10000", %{name: "Belanja Hemat"})
      %{user: user, coffee: coffee, tea: tea, promotion: promotion}
    end

    defp cashier_with(user, products) do
      Enum.reduce(
        products,
        mount_live(CashierLive, user),
        &event(&2, "add", %{"id" => &1.id})
      )
    end

    # What the amounts under a cart (or in the popup) say, in their order.
    defp amounts(html) do
      ~r{<dt[^>]*>\s*(.*?)\s*</dt>\s*<dd[^>]*>\s*(.*?)\s*</dd>}s
      |> Regex.scan(html, capture: :all_but_first)
      |> Enum.map(&List.to_tuple/1)
      |> Enum.filter(fn {label, _} ->
        label in ["Hemat promo", "Subtotal", "Belanja Hemat", "Diskon", "Total"]
      end)
    end

    defp popup_html(socket) do
      socket
      |> event("review_checkout")
      |> html()
      |> String.split(~s(id="confirm-sale-content"), parts: 2)
      |> List.last()
    end

    test "says how much is missing, then takes it off under the subtotal", ctx do
      socket = cashier_with(ctx.user, [ctx.coffee])
      assert html(socket) =~ @reminder
      assert amounts(html(socket)) == [{"Subtotal", "Rp 92.000"}, {"Total", "Rp 92.000"}]

      socket = event(socket, "add", %{"id" => ctx.tea.id})
      refute html(socket) =~ "kurang Rp"

      reached = [
        {"Subtotal", "Rp 108.000"},
        {"Belanja Hemat", "−Rp 10.000"},
        {"Total", "Rp 98.000"}
      ]

      assert amounts(html(socket)) == reached
      # Each line at its own price.
      assert html(socket) =~ "Rp 16.000"

      paying = event(socket, "payment", %{"amount_paid" => "98000"})
      assert amounts(popup_html(paying)) == reached

      sold = checkout(paying)
      assert Decimal.equal?(sold.assigns.last_sale.total, 98_000)
      assert html(sold) =~ "Belanja Hemat"
    end

    test "goods on consignment don't count, and the reminder says so", ctx do
      consigned =
        product_fixture(
          price: Decimal.new("50000"),
          consignment: true,
          supplier_id: supplier_fixture().id
        )

      socket = cashier_with(ctx.user, [ctx.coffee, consigned])
      assert html(socket) =~ @reminder <> " (barang titipan tidak dihitung)"
      assert Decimal.equal?(socket.assigns.total, 142_000)

      refute html(cashier_with(ctx.user, [ctx.coffee])) =~ "barang titipan"
    end

    test "a promotion that ended meanwhile: the sale is refused, the screen catches up", ctx do
      socket = cashier_with(ctx.user, [ctx.coffee, ctx.tea])
      {:ok, _} = Promotions.set_active(promo_admin(), ctx.promotion, false)

      socket = socket |> event("payment", %{"amount_paid" => "108000"}) |> checkout()

      assert flash(socket, :error) =~ "Harga atau promo berubah"
      assert socket.assigns.last_sale == nil
      assert Decimal.equal?(socket.assigns.total, 108_000)
      refute html(socket) =~ "Belanja Hemat"
    end

    test "a manual discount goes by what is left after it", ctx do
      {:ok, _} = Promotions.set_cashier_discount_limit(promo_admin(), "10")

      # 9.200 is 10% of 92.000; of 98.000 it may be 9.800.
      socket =
        ctx.user
        |> cashier_with([ctx.coffee])
        |> event("payment", %{"discount" => "9201", "amount_paid" => "200000"})

      assert html(socket) =~ "Diskon maksimal 10% dari subtotal."

      socket = event(socket, "add", %{"id" => ctx.tea.id})
      assert socket.assigns.can_checkout

      over = event(socket, "payment", %{"discount" => "9801", "amount_paid" => "200000"})
      refute over.assigns.can_checkout
      assert html(over) =~ "Diskon maksimal 10% dari subtotal setelah promo."

      paying = event(socket, "payment", %{"discount" => "9800", "amount_paid" => "200000"})

      assert amounts(popup_html(paying)) == [
               {"Subtotal", "Rp 108.000"},
               {"Belanja Hemat", "−Rp 10.000"},
               {"Diskon", "−Rp 9.800"},
               {"Total", "Rp 88.200"}
             ]
    end

    # 9.900 is allowed of 99.000, not of the 98.000 left of 108.000.
    test "a manual discount allowed until it came in: the screen says why not", ctx do
      {:ok, _} = Promotions.set_cashier_discount_limit(promo_admin(), "10")
      cake = product_fixture(price: Decimal.new("7000"), stock: 10)
      bread = product_fixture(price: Decimal.new("9000"), stock: 10)

      socket =
        ctx.user
        |> cashier_with([ctx.coffee, cake])
        |> event("payment", %{"discount" => "9900", "amount_paid" => "200000"})

      assert socket.assigns.can_checkout

      socket = event(socket, "add", %{"id" => bread.id})
      refute socket.assigns.can_checkout
      assert html(socket) =~ "Diskon maksimal 10% dari subtotal setelah promo."
    end

    test "with a product promotion each has its row", ctx do
      promotion_fixture(%{product_ids: [ctx.tea.id], value: "10"})
      socket = cashier_with(ctx.user, [ctx.coffee, ctx.tea])

      assert amounts(html(socket)) == [
               {"Hemat promo", "−Rp 1.600"},
               {"Subtotal", "Rp 106.400"},
               {"Belanja Hemat", "−Rp 10.000"},
               {"Total", "Rp 96.400"}
             ]
    end
  end

  describe "promotions at the cashier" do
    import Zahlungs.PromotionsFixtures

    alias Zahlungs.Promotions

    setup do
      user = user_on_shift_fixture()
      product = product_fixture(price: Decimal.new("10000"), stock: 10)
      promotion = promotion_fixture(%{product_ids: [product.id]})
      socket = CashierLive |> mount_live(user) |> event("add", %{"id" => product.id})
      %{user: user, product: product, promotion: promotion, socket: socket}
    end

    test "the cart shows the promotion and what it saves", ctx do
      assert [%{discount: discount}] = ctx.socket.assigns.priced_cart
      assert Decimal.equal?(discount, Decimal.new("1000"))
      assert Decimal.equal?(ctx.socket.assigns.total, Decimal.new("9000"))

      html = html(ctx.socket)
      assert html =~ ctx.promotion.name
      assert html =~ "Hemat promo"

      paying = event(ctx.socket, "payment", %{"amount_paid" => "9000"})

      [_, popup] =
        paying
        |> event("review_checkout")
        |> html()
        |> String.split(~s(id="confirm-sale-content"), parts: 2)

      assert popup =~ ctx.promotion.name
      assert popup =~ "Hemat promo"

      socket = checkout(paying)
      assert [item] = socket.assigns.last_sale.items
      assert Decimal.equal?(item.discount, Decimal.new("1000"))
      assert html(socket) =~ ctx.promotion.name
    end

    test "a promotion that ended meanwhile: the sale is refused and the screen catches up", ctx do
      {:ok, _} = Promotions.set_active(promo_admin(), ctx.promotion, false)

      socket = ctx.socket |> event("payment", %{"amount_paid" => "9000"}) |> checkout()

      assert flash(socket, :error) =~ "Harga atau promo berubah"
      assert socket.assigns.last_sale == nil
      assert Decimal.equal?(socket.assigns.total, Decimal.new("10000"))
    end

    test "a cashier's manual discount over the limit can't be completed", ctx do
      {:ok, _} = Promotions.set_cashier_discount_limit(promo_admin(), "10")

      socket =
        CashierLive
        |> mount_live(ctx.user)
        |> event("add", %{"id" => ctx.product.id})
        |> event("payment", %{"discount" => "901", "amount_paid" => "9000"})

      refute socket.assigns.can_checkout
      assert html(socket) =~ "Diskon maksimal 10% dari subtotal."

      socket = event(socket, "payment", %{"discount" => "900", "amount_paid" => "9000"})
      assert socket.assigns.can_checkout
    end

    test "buy 2 get 1: the cart says when one more is free, then takes it off", ctx do
      product = product_fixture(price: Decimal.new("10000"), stock: 10)
      promotion = buy_get_fixture(2, 1, %{product_ids: [product.id]})
      reminder = "Beli 2 gratis 1: tambah 1 #{product.name} lagi, gratis"

      socket =
        CashierLive
        |> mount_live(ctx.user)
        |> event("add", %{"id" => product.id})

      refute html(socket) =~ "Beli 2 gratis 1"

      two = event(socket, "inc", %{"id" => product.id})
      assert html(two) =~ reminder
      refute html(two) =~ "Hemat promo"
      refute html(two) =~ promotion.name

      three = event(two, "inc", %{"id" => product.id})
      refute html(three) =~ reminder
      assert html(three) =~ "Hemat promo"
      assert html(three) =~ promotion.name
      assert Decimal.equal?(three.assigns.total, 20_000)

      again = event(three, "dec", %{"id" => product.id})
      assert html(again) =~ reminder
      assert Decimal.equal?(again.assigns.total, 20_000)
    end

    test "the reminder names the cheaper one: one more of the dear one isn't free", ctx do
      category = category_fixture()

      [dear, cheap] =
        for {name, price} <- [{"Kopi Contoh", "25000"}, {"Teh Contoh", "5000"}],
            do: product_fixture(name: name, price: Decimal.new(price), category_id: category.id)

      buy_get_fixture(2, 1, %{category_ids: [category.id]})

      socket =
        CashierLive
        |> mount_live(ctx.user)
        |> event("add", %{"id" => dear.id})
        |> event("add", %{"id" => cheap.id})

      assert html(socket) =~ "Beli 2 gratis 1: tambah 1 Teh Contoh lagi, gratis"

      free = event(socket, "inc", %{"id" => cheap.id})
      assert Decimal.equal?(free.assigns.total, socket.assigns.total)
    end

    test "buy 2 get 1 over two products: paid as shown, only the free line says so", ctx do
      category = category_fixture()

      [cheap, dear] =
        for price <- ["5000", "25000"],
            do: product_fixture(price: Decimal.new(price), stock: 5, category_id: category.id)

      promotion = buy_get_fixture(2, 1, %{category_ids: [category.id]})
      named = fn html -> length(String.split(html, promotion.name)) - 1 end

      # The dear one first: the sale has the lines the other way round.
      socket =
        CashierLive
        |> mount_live(ctx.user)
        |> event("add", %{"id" => dear.id})
        |> event("inc", %{"id" => dear.id})
        |> event("add", %{"id" => cheap.id})
        |> event("payment", %{"amount_paid" => "50000"})

      assert Decimal.equal?(socket.assigns.total, 50_000)
      assert named.(html(socket)) == 1
      refute html(socket) =~ "−Rp 0"

      [_, popup] =
        socket
        |> event("review_checkout")
        |> html()
        |> String.split(~s(id="confirm-sale-content"), parts: 2)

      assert named.(popup) == 1
      refute popup =~ "−Rp 0"

      paid = checkout(socket)
      assert Decimal.equal?(paid.assigns.last_sale.total, 50_000)
      assert named.(html(paid)) == 1
      refute html(paid) =~ "−Rp 0"
    end

    test "buy 2 get 1 turned off while the cart is open: refused, then all three are paid", ctx do
      product = product_fixture(price: Decimal.new("10000"), stock: 10)
      promotion = buy_get_fixture(2, 1, %{product_ids: [product.id]})

      socket =
        CashierLive
        |> mount_live(ctx.user)
        |> event("add", %{"id" => product.id})
        |> event("inc", %{"id" => product.id})
        |> event("inc", %{"id" => product.id})
        |> event("payment", %{"amount_paid" => "20000"})

      {:ok, _} = Promotions.set_active(promo_admin(), promotion, false)
      socket = checkout(socket)

      assert flash(socket, :error) =~ "Harga atau promo berubah"
      assert socket.assigns.last_sale == nil
      assert Decimal.equal?(socket.assigns.total, 30_000)
      refute html(socket) =~ "Beli 2 gratis 1"
    end
  end
end
