defmodule ZahlungsWeb.ProductLiveTest do
  @moduledoc """
  Admin product management tests: router-level role gating via `get/2`, and the
  list's filters and row actions by driving the LiveView's callbacks (see
  `ZahlungsWeb.LiveDriver`). The create/edit form is a live component and is
  covered through the `Zahlungs.Catalog` context tests.
  """
  use ZahlungsWeb.ConnCase, async: true

  import Zahlungs.AccountsFixtures
  import Zahlungs.StoresFixtures
  import Zahlungs.CatalogFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.Catalog
  alias ZahlungsWeb.ProductLive

  defp admin_fixture do
    {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
    admin
  end

  defp ids(socket), do: Enum.map(socket.assigns.products, & &1.id)

  describe "/products access control" do
    test "redirects guests to the log in page", %{conn: conn} do
      conn = get(conn, "/products")
      assert redirected_to(conn) == "/users/log_in"
    end

    test "redirects authenticated non-admins to /", %{conn: conn} do
      conn = conn |> log_in_user(user_fixture()) |> get("/products")
      assert redirected_to(conn) == "/"
    end

    test "renders for admins", %{conn: conn} do
      conn = conn |> log_in_user(admin_fixture()) |> get("/products")
      assert html_response(conn, 200) =~ "Product Management"
    end
  end

  describe "/categories access control" do
    test "redirects authenticated non-admins to /", %{conn: conn} do
      conn = conn |> log_in_user(user_fixture()) |> get("/categories")
      assert redirected_to(conn) == "/"
    end

    test "renders for admins", %{conn: conn} do
      conn = conn |> log_in_user(admin_fixture()) |> get("/categories")
      assert html_response(conn, 200) =~ "Categories"
    end
  end

  describe "menu products" do
    require Phoenix.LiveViewTest
    alias Zahlungs.Catalog.Product

    defp render_form(product) do
      Phoenix.LiveViewTest.render_component(ProductLive.FormComponent,
        id: :new,
        product: product,
        action: :new,
        title: "New Product",
        scope: store_scope(),
        patch: "/products"
      )
    end

    test "the form offers Barang and Menu" do
      html = render_form(%Product{})
      radios = Regex.scan(~r/<input[^>]*name="product\[kind\]"[^>]*>/, html) |> List.flatten()

      assert Enum.any?(radios, &(&1 =~ ~s(value="goods") and &1 =~ "checked"))
      assert Enum.any?(radios, &(&1 =~ ~s(value="menu")))
      assert html =~ "Barang (punya stok)"
      assert html =~ "Menu (tanpa stok)"
      assert html =~ ~s(name="product[barcode]")
      assert html =~ ~s(name="product[stock]")
    end

    test "editing a menu product starts its stock field at 0, not 999" do
      {:ok, socket} =
        ProductLive.FormComponent.update(
          %{
            id: 1,
            product: %Product{kind: "menu", stock: Product.menu_max_quantity()},
            action: :edit,
            title: "Edit Product",
            scope: store_scope(),
            patch: "/products"
          },
          %Phoenix.LiveView.Socket{}
        )

      assert socket.assigns.form[:stock].value == 0
    end

    test "a menu product has no barcode, consignment or stock fields" do
      html = render_form(%Product{kind: "menu"})

      refute html =~ ~s(name="product[barcode]")
      refute html =~ "barcode-scan-toggle"
      refute html =~ ~s(name="product[consignment]")
      refute html =~ ~s(name="product[stock]")

      assert html =~
               "Menu tidak punya stok, barcode, atau titip jual. Foto disarankan untuk tampil di kasir."
    end

    test "a new product is a menu in a coffee organization, goods in a shop" do
      admin = admin_fixture()
      assert mount_live(ProductLive.Index, admin, action: :new).assigns.product.kind == "goods"

      {:ok, _} = Zahlungs.Organizations.set_business_type(admin, "coffee")
      assert mount_live(ProductLive.Index, admin, action: :new).assigns.product.kind == "menu"
    end

    test "the list shows Menu and a dash for its stock, and filters by kind" do
      menu = product_fixture(%{kind: "menu"})
      goods = product_fixture()
      socket = mount_live(ProductLive.Index, admin_fixture())

      found = event(socket, "filter", %{"search" => menu.sku})
      assert ids(found) == [menu.id]
      [card] = Regex.run(~r/<div[^>]*id="product-card-#{menu.id}".*?<\/div>/s, html(found))
      assert card =~ "Menu"
      [table] = Regex.run(~r/<table.*?<\/table>/s, html(found))
      assert table =~ "Menu"
      assert table =~ "—"
      refute html(found) =~ "999"

      both = %{"search" => "", "kind" => "menu"}
      assert menu.id in ids(event(socket, "filter", both))
      refute goods.id in ids(event(socket, "filter", both))
      assert goods.id in ids(event(socket, "filter", %{both | "kind" => "goods"}))
    end

    test "the Stock column holds the number only" do
      goods = product_fixture(%{stock: 37})

      found =
        ProductLive.Index
        |> mount_live(admin_fixture())
        |> event("filter", %{"search" => goods.sku})

      [table] = Regex.run(~r/<table.*?<\/table>/s, html(found))
      assert table =~ "37"
      refute table =~ "Stock 37"
    end

    test "in all stores a menu row still shows a dash" do
      menu = product_fixture(%{kind: "menu"})

      found =
        ProductLive.Index
        |> mount_live(admin_fixture(), store: "all")
        |> event("filter", %{"search" => menu.sku})

      assert ids(found) == [menu.id]
      refute html(found) =~ "999"
    end
  end

  describe "photo" do
    require Phoenix.LiveViewTest
    alias Zahlungs.Catalog.Product
    alias ZahlungsWeb.ProductLive.FormComponent

    defp render_photo_form(product) do
      Phoenix.LiveViewTest.render_component(FormComponent,
        id: :new,
        product: product,
        action: :edit,
        title: "Edit Product",
        scope: store_scope(),
        patch: "/products"
      )
    end

    # The value of the link field (empty when it has none).
    defp link_value(html) do
      [input] = Regex.run(~r/<input[^>]*name="product\[image_link\]"[^>]*>/, html)

      case Regex.run(~r/value="([^"]*)"/, input) do
        [_, value] -> value
        nil -> ""
      end
    end

    # The form component on a bare socket, as the product page mounts it.
    defp form_socket(product) do
      {:ok, socket} =
        FormComponent.update(
          %{
            id: product.id,
            product: product,
            action: :edit,
            title: "Edit Product",
            scope: store_scope(),
            patch: "/products"
          },
          %Phoenix.LiveView.Socket{
            assigns: %{
              __changed__: %{},
              flash: %{},
              myself: %Phoenix.LiveComponent.CID{cid: 1}
            }
          }
        )

      socket
    end

    defp save(socket, params) do
      {:noreply, socket} = FormComponent.handle_event("save", %{"product" => params}, socket)
      socket
    end

    test "an unclear price is told and not saved, not read as another" do
      product = product_fixture(price: Decimal.new("2000"))
      typed = %{"name" => product.name, "price" => "1500000.00"}

      {:noreply, socket} =
        FormComponent.handle_event(
          "validate",
          %{"product" => typed, "_target" => ["product", "price"]},
          form_socket(product)
        )

      told = fn socket ->
        socket.assigns
        |> Map.put(:__changed__, nil)
        |> FormComponent.render()
        |> Phoenix.LiveViewTest.rendered_to_string()
      end

      assert told.(socket) =~ "tulis seperti 1.500.000"
      assert told.(socket) =~ "data-strict"

      socket = save(socket, typed)
      assert told.(socket) =~ "tulis seperti 1.500.000"
      assert Decimal.equal?(Catalog.get_product!(store_scope(), product.id).price, 2000)

      save(form_socket(product), %{typed | "price" => "1.500.000,00"})
      assert Decimal.equal?(Catalog.get_product!(store_scope(), product.id).price, 1_500_000)
    end

    @jpeg <<0xFF, 0xD8, 0xFF, 0xE0>> <> "jpeg"

    test "a link typed after Hapus foto is kept" do
      {:ok, product} =
        Catalog.create_product(store_scope(), %{name: "Kopi foto", price: 1000},
          photo: {:upload, @jpeg}
        )

      {:noreply, socket} = FormComponent.handle_event("remove_photo", %{}, form_socket(product))
      save(socket, %{"name" => product.name, "image_link" => "https://contoh.id/baru.jpg"})

      assert Catalog.get_product!(store_scope(), product.id).image_url ==
               "https://contoh.id/baru.jpg"
    end

    test "a photo picked before a failed save is saved with the next one" do
      {:ok, product} = Catalog.create_product(store_scope(), %{name: "Kopi tanpa foto", price: 1})

      # The picked photo was taken out of the upload by a save that failed.
      socket = product |> form_socket() |> Phoenix.Component.assign(:pending_photo, @jpeg)

      failed = save(socket, %{"name" => ""})
      assert failed.assigns.pending_photo == @jpeg
      assert html_of_form(failed) =~ "Foto yang dipilih belum tersimpan"
      assert is_nil(Catalog.get_product!(store_scope(), product.id).image_url)

      saved = save(failed, %{"name" => "Kopi dengan foto"})
      image = Catalog.get_product!(store_scope(), product.id).image_url
      assert image =~ "/uploads/products/"
      assert is_nil(saved.assigns.pending_photo)
    end

    defp html_of_form(socket) do
      socket.assigns
      |> FormComponent.render()
      |> Phoenix.HTML.Safe.to_iodata()
      |> IO.iodata_to_binary()
    end

    test "photo_choice picks the upload, then Hapus foto, else nothing" do
      assert FormComponent.photo_choice(["bytes"], false) == {:upload, "bytes"}
      assert FormComponent.photo_choice(["bytes"], true) == {:upload, "bytes"}
      assert FormComponent.photo_choice([], true) == :remove
      assert FormComponent.photo_choice([], false) == nil
    end

    test "the form has a photo section with a picker and a link field" do
      html = render_photo_form(%Product{})

      assert html =~ "Foto"
      assert html =~ "Pilih foto"
      assert html =~ "JPG, PNG atau WebP. Dikecilkan otomatis."
      assert html =~ "atau pakai link gambar"

      [section] = Regex.run(~r/<div[^>]*phx-hook="PhotoResize".*?atau pakai link gambar/s, html)

      [file_input] =
        Regex.run(~r/<input[^>]*type="file"[^>]*data-phx-upload-ref[^>]*>/, section) ||
          Regex.run(~r/<input[^>]*data-phx-upload-ref[^>]*type="file"[^>]*>/, section)

      assert file_input =~ ".jpg"
      assert file_input =~ ".webp"

      refute html =~ ~s(name="product[image_url]")
      assert link_value(html) == ""
      refute html =~ "Hapus foto"
    end

    test "an uploaded photo is shown, can be removed, and leaves the link field empty" do
      address = "/uploads/products/42/#{String.duplicate("c", 32)}.jpg"
      html = render_photo_form(%Product{image_url: address})

      assert html =~ ~s(src="#{address}")
      assert html =~ "Hapus foto"
      assert link_value(html) == ""
    end

    test "a product with a link shows it in the link field" do
      html = render_photo_form(%Product{image_url: "https://contoh.id/es-kopi.jpg"})

      assert link_value(html) == "https://contoh.id/es-kopi.jpg"
      assert html =~ ~s(src="https://contoh.id/es-kopi.jpg")
    end
  end

  describe "product list" do
    setup do
      product = product_fixture()
      %{product: product, socket: mount_live(ProductLive.Index, admin_fixture())}
    end

    test "search by SKU and the active filter narrow the list",
         %{socket: socket, product: product} do
      found = event(socket, "filter", %{"search" => product.sku})
      assert ids(found) == [product.id]
      assert html(found) =~ product.name

      assert ids(event(socket, "filter", %{"search" => product.sku, "active" => "false"})) == []

      {:ok, _} = Catalog.set_product_active(product, false)

      assert ids(event(socket, "filter", %{"search" => product.sku, "active" => "false"})) ==
               [product.id]
    end

    test "scanning a code searches for it and beeps", %{socket: socket, product: product} do
      hit = event(socket, "scan", %{"q" => product.sku})
      assert ids(hit) == [product.id]
      assert pushed_events(hit) == [{"beep", %{type: "ok"}}]

      code = "NO-SUCH-#{System.unique_integer([:positive])}"
      miss = event(socket, "scan", %{"search" => code})
      assert ids(miss) == []
      assert pushed_events(miss) == [{"beep", %{type: "error"}}]
      assert flash(miss, :error) =~ code
    end

    test "each product is also a card with its actions, the table only on wide screens",
         %{socket: socket, product: product} do
      rendered = socket |> event("filter", %{"search" => product.sku}) |> html()

      assert rendered =~ ~s(class="mt-4 space-y-2 lg:hidden")
      assert rendered =~ ~s(class="hidden lg:block")

      [_, card] = Regex.run(~r{id="product-card-#{product.id}"[^>]*>(.*?)</div>}s, rendered)

      assert card =~ product.name
      assert card =~ product.sku
      assert card =~ "Stock #{product.stock}"
      assert card =~ ZahlungsWeb.CoreComponents.format_money(product.price)
      assert card =~ "Active"
      assert card =~ ~s(href="/products/#{product.id}/edit")
      assert card =~ "toggle_active"
      assert card =~ "Deactivate"
      assert card =~ "delete"
    end

    test "with no match the cards say so", %{socket: socket} do
      code = "NO-SUCH-#{System.unique_integer([:positive])}"

      assert socket |> event("filter", %{"search" => code}) |> html() =~ "Tidak ada produk."
    end

    test "toggle_active deactivates and reactivates a product",
         %{socket: socket, product: product} do
      socket = event(socket, "toggle_active", %{"id" => product.id})
      refute Catalog.get_product!(store_scope(), product.id).active

      event(socket, "toggle_active", %{"id" => product.id})
      assert Catalog.get_product!(store_scope(), product.id).active
    end

    test "delete removes the product from the list but keeps its row for history",
         %{socket: socket, product: product} do
      socket =
        socket
        |> event("filter", %{"search" => product.sku})
        |> event("delete", %{"id" => product.id})

      assert flash(socket, :info) == "Product deleted"
      assert ids(socket) == []
      assert Zahlungs.Repo.get!(Zahlungs.Catalog.Product, product.id).deleted_at
    end

    test "the edit action loads the product into the form", %{product: product} do
      socket =
        mount_live(ProductLive.Index, admin_fixture(),
          action: :edit,
          params: %{"id" => "#{product.id}"}
        )

      assert socket.assigns.page_title == "Edit Product"
      assert socket.assigns.product.id == product.id
    end
  end

  describe "paging" do
    setup do
      label = "Paged #{System.unique_integer([:positive])}"
      for n <- 1..26, do: product_fixture(name: "#{label} #{n}")

      socket =
        ProductLive.Index |> mount_live(admin_fixture()) |> event("filter", %{"search" => label})

      %{label: label, socket: socket}
    end

    test "shows 25 per page and clamps out-of-range pages", %{socket: socket} do
      assert socket.assigns.total == 26
      assert socket.assigns.total_pages == 2
      assert length(socket.assigns.products) == 25
      assert html(socket) =~ "Menampilkan 1–25 dari 26 produk"

      # The page buttons push the page as a JSON number.
      last = event(socket, "page", %{"to" => 2})
      assert last.assigns.page == 2
      assert length(last.assigns.products) == 1
      assert ids(last) -- ids(socket) == ids(last)
      assert html(last) =~ "Menampilkan 26–26 dari 26 produk"

      assert event(last, "page", %{"to" => "99"}).assigns.page == 2
      assert event(last, "page", %{"to" => "0"}).assigns.page == 1
    end

    test "a new filter or scan goes back to the first page", %{socket: socket, label: label} do
      last = event(socket, "page", %{"to" => 2})

      assert event(last, "filter", %{"search" => label, "active" => "true"}).assigns.page == 1
      assert event(last, "scan", %{"q" => label}).assigns.page == 1
    end

    test "row actions keep the page, unless it no longer exists", %{socket: socket} do
      last = event(socket, "page", %{"to" => 2})
      [only] = last.assigns.products

      toggled = event(last, "toggle_active", %{"id" => only.id})
      assert toggled.assigns.page == 2
      assert ids(toggled) == [only.id]

      deleted = event(toggled, "delete", %{"id" => only.id})
      assert deleted.assigns.page == 1
      assert deleted.assigns.total == 25
      assert length(deleted.assigns.products) == 25
    end
  end
end
