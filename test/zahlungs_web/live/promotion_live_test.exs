defmodule ZahlungsWeb.PromotionLiveTest do
  @moduledoc """
  The admin's promotions page and the promotion figures in the sales report.
  Access through `get/2`, behaviour through `ZahlungsWeb.LiveDriver`.
  """
  use ZahlungsWeb.ConnCase, async: true

  import Zahlungs.AccountsFixtures
  import Zahlungs.CatalogFixtures
  import Zahlungs.PromotionsFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{LocalTime, Promotions, Sales}
  alias ZahlungsWeb.PromotionLive

  defp admin do
    {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
    admin
  end

  test "cashiers are sent away, admins see the page", %{conn: conn} do
    assert conn |> log_in_user(user_fixture()) |> get("/admin/promotions") |> redirected_to() ==
             "/"

    assert conn |> log_in_user(admin()) |> get("/admin/promotions") |> html_response(200) =~
             "Promo"
  end

  test "an admin creates a promotion on a product found by search" do
    product = product_fixture(name: "Sabun Wangi #{System.unique_integer([:positive])}")
    name = "Promo Sabun #{System.unique_integer([:positive])}"
    today = LocalTime.today(default_store())

    socket =
      PromotionLive.Index
      |> mount_live(admin(), action: :new)
      |> event("product_search", %{"q" => product.name})

    assert html(socket) =~ product.name

    socket =
      socket
      |> event("add_product", %{"id" => product.id})
      |> event("save", %{
        "promotion" => %{
          "name" => name,
          "kind" => "percent",
          "value" => "15",
          "starts_on" => Date.to_iso8601(today),
          "ends_on" => Date.to_iso8601(Date.add(today, 3)),
          "all_stores" => "true",
          "active" => "true"
        }
      })

    assert live_redirect(socket) == "/admin/promotions"

    assert %{promotion: promotion} =
             Enum.find(Promotions.list_promotions(), &(&1.promotion.name == name))

    assert Promotions.get_promotion!(promotion.id).product_ids == [product.id]
    assert html(socket) =~ name
  end

  test "a rupiah value takes thousands dots, a percent keeps its decimals" do
    product = product_fixture()
    admin = admin()
    today = LocalTime.today(default_store())

    for {kind, typed, stored, shown} <- [
          {"amount", "1.500", "1500", "1.500"},
          {"percent", "2.5", "2.5", "2,5"},
          {"percent", "2,5", "2.5", "2,5"}
        ] do
      name = "Promo #{System.unique_integer([:positive])}"

      PromotionLive.Index
      |> mount_live(admin, action: :new)
      |> event("product_search", %{"q" => product.sku})
      |> event("add_product", %{"id" => product.id})
      |> event("save", %{
        "promotion" => %{
          "name" => name,
          "kind" => kind,
          "value" => typed,
          "starts_on" => Date.to_iso8601(today),
          "ends_on" => Date.to_iso8601(today),
          "all_stores" => "true"
        }
      })

      assert %{promotion: promotion} =
               Enum.find(Promotions.list_promotions(), &(&1.promotion.name == name))

      assert Decimal.equal?(promotion.value, Decimal.new(stored))

      edit =
        PromotionLive.Index
        |> mount_live(admin, action: :edit, params: %{"id" => to_string(promotion.id)})
        |> html()

      [field] = Regex.run(~r{<input[^>]*name="promotion\[value\]"[^>]*>}, edit)
      assert field =~ ~s(value="#{shown}")
    end
  end

  test "an unclear rupiah value is refused, not read as another" do
    product = product_fixture()
    name = "Promo #{System.unique_integer([:positive])}"
    today = Date.to_iso8601(LocalTime.today(default_store()))

    socket =
      PromotionLive.Index
      |> mount_live(admin(), action: :new)
      |> event("add_product", %{"id" => product.id})
      |> event("save", %{
        "promotion" => %{
          "name" => name,
          "kind" => "amount",
          "value" => "1500.00",
          "starts_on" => today,
          "ends_on" => today,
          "all_stores" => "true"
        }
      })

    assert flash(socket, :error) == "Nilai: tulis seperti 1.500.000."
    refute Enum.any?(Promotions.list_promotions(), &(&1.promotion.name == name))
  end

  test "each picked product has a button of its own to take it off" do
    [tea, coffee] = for name <- ["Teh Contoh", "Kopi Contoh"], do: product_fixture(name: name)

    socket =
      for product <- [tea, coffee],
          reduce: mount_live(PromotionLive.Index, admin(), action: :new) do
        socket ->
          socket
          |> event("product_search", %{"q" => product.sku})
          |> event("add_product", %{"id" => product.id})
      end

    assert html(socket) =~ ~s(aria-label="Hapus Teh Contoh")
    assert html(socket) =~ ~s(aria-label="Hapus Kopi Contoh")

    socket = event(socket, "remove_product", %{"id" => tea.id})
    refute html(socket) =~ "Teh Contoh"
    assert html(socket) =~ ~s(aria-label="Hapus Kopi Contoh")
  end

  describe "buy X, get Y free" do
    # The form as the browser sends it, with what the visible fields hold.
    defp form_params(extra) do
      today = LocalTime.today(default_store())

      Map.merge(
        %{
          "name" => "Promo #{System.unique_integer([:positive])}",
          "kind" => "percent",
          "value" => "",
          "starts_on" => Date.to_iso8601(today),
          "ends_on" => Date.to_iso8601(Date.add(today, 3)),
          "all_stores" => "true",
          "active" => "true"
        },
        extra
      )
    end

    # The <input> tag of a field, nil when the form doesn't have it.
    defp field(socket, name) do
      case Regex.run(~r{<input[^>]*name="promotion\[#{name}\]"[^>]*>}, html(socket)) do
        [tag] -> tag
        nil -> nil
      end
    end

    defp change(socket, params), do: event(socket, "change", %{"promotion" => params})

    test "choosing it asks for Beli and Gratis instead of a value" do
      socket = mount_live(PromotionLive.Index, admin(), action: :new)

      assert field(socket, "value")
      refute field(socket, "buy_quantity")
      refute field(socket, "free_quantity")

      socket = change(socket, form_params(%{"kind" => "buy_get"}))

      refute field(socket, "value")
      assert field(socket, "buy_quantity") =~ ~s(value="2")
      assert field(socket, "free_quantity") =~ ~s(value="1")
      # Nothing was sent yet, so nothing is wrong yet.
      refute html(socket) =~ "pilih minimal satu"
    end

    test "nothing typed is lost when the kind changes" do
      category = category_fixture()
      store = store_fixture()

      typed =
        form_params(%{
          "name" => "Promo Akhir Tahun",
          "kind" => "amount",
          "value" => "1.500",
          "ends_on" => "2031-12-31",
          "category_ids" => ["#{category.id}"],
          "all_stores" => "false",
          "store_ids" => ["#{store.id}"],
          "active" => "false"
        })

      ticked = fn socket, name, id ->
        html(socket) =~
          ~r{<input[^>]*name="promotion\[#{name}\]\[\]"[^>]*value="#{id}"[^>]* checked}
      end

      on? = fn socket, name ->
        html(socket) =~
          ~r{<input[^>]*type="checkbox"[^>]*name="promotion\[#{name}\]"[^>]* checked}
      end

      as_typed = fn socket ->
        assert field(socket, "name") =~ ~s(value="Promo Akhir Tahun")
        assert field(socket, "ends_on") =~ ~s(value="2031-12-31")
        assert ticked.(socket, "category_ids", category.id)
        assert ticked.(socket, "store_ids", store.id)
        refute on?.(socket, "all_stores")
        refute on?.(socket, "active")
      end

      socket = PromotionLive.Index |> mount_live(admin(), action: :new) |> change(typed)
      as_typed.(socket)
      assert field(socket, "value") =~ ~s(value="1.500")

      # The browser sends only the fields it shows.
      buying = typed |> Map.delete("value") |> Map.put("kind", "buy_get")
      socket = change(socket, Map.put(typed, "kind", "buy_get"))
      as_typed.(socket)

      socket =
        change(socket, Map.merge(buying, %{"buy_quantity" => "3", "free_quantity" => "2"}))

      socket =
        change(
          socket,
          Map.merge(buying, %{"kind" => "amount", "buy_quantity" => "3", "free_quantity" => "2"})
        )

      as_typed.(socket)
      assert field(socket, "value") =~ ~s(value="1.500")

      socket = change(socket, Map.put(typed, "kind", "buy_get"))
      assert field(socket, "buy_quantity") =~ ~s(value="3")
      assert field(socket, "free_quantity") =~ ~s(value="2")
    end

    test "an unchanged category stays ticked while another field is typed" do
      category = category_fixture()
      promotion = buy_get_fixture(2, 1, %{category_ids: [category.id]})

      ticked =
        ~r{<input[^>]*name="promotion\[category_ids\]\[\]"[^>]*value="#{category.id}"[^>]* checked}

      socket =
        mount_live(PromotionLive.Index, admin(),
          action: :edit,
          params: %{"id" => "#{promotion.id}"}
        )

      assert html(socket) =~ ticked

      typed =
        form_params(%{
          "kind" => "buy_get",
          "buy_quantity" => "2",
          "free_quantity" => "1",
          "category_ids" => ["#{category.id}"]
        })

      assert socket |> change(typed) |> html() =~ ticked
      refute socket |> change(Map.delete(typed, "category_ids")) |> html() =~ ticked
    end

    test "a stored name can be emptied to type another" do
      promotion = promotion_fixture(%{name: "Promo Lama"})
      params = %{"id" => "#{promotion.id}"}
      typed = form_params(%{"value" => "10"})

      socket =
        PromotionLive.Index
        |> mount_live(admin(), action: :edit, params: params)
        |> change(Map.put(typed, "name", ""))

      refute field(socket, "name") =~ "Promo Lama"

      socket = change(socket, Map.put(typed, "name", "Promo Baru"))
      assert field(socket, "name") =~ ~s(value="Promo Baru")
    end

    test "after a lost connection the form has its products again" do
      product = product_fixture(name: "Sabun Contoh #{System.unique_integer([:positive])}")
      category = category_fixture()
      admin = admin()

      first =
        PromotionLive.Index
        |> mount_live(admin, action: :new)
        |> event("product_search", %{"q" => product.sku})
        |> event("add_product", %{"id" => product.id})

      # What the browser keeps of them, and the event it sends them with.
      assert html(first) =~
               ~s(<input type="hidden" name="promotion[product_ids][]" value="#{product.id}">)

      assert html(first) =~ ~s(phx-auto-recover="recover")

      typed =
        form_params(%{
          "kind" => "buy_get",
          "buy_quantity" => "3",
          "free_quantity" => "1",
          "category_ids" => ["#{category.id}"],
          "product_ids" => ["#{product.id}", "0", "abc"]
        })

      socket =
        PromotionLive.Index
        |> mount_live(admin, action: :new)
        |> event("recover", %{"promotion" => typed})

      assert html(socket) =~ product.name
      assert field(socket, "buy_quantity") =~ ~s(value="3")

      socket = event(socket, "save", %{"promotion" => typed})
      assert live_redirect(socket) == "/admin/promotions"

      assert %{promotion: %{id: id}} =
               Enum.find(Promotions.list_promotions(), &(&1.promotion.name == typed["name"]))

      promotion = Promotions.get_promotion!(id)
      assert {promotion.product_ids, promotion.category_ids} == {[product.id], [category.id]}

      # One taken off before the connection was lost stays off.
      edit = mount_live(PromotionLive.Index, admin, action: :edit, params: %{"id" => "#{id}"})
      assert html(edit) =~ ~s(name="promotion[product_ids][]")
      edit = event(edit, "recover", %{"promotion" => Map.delete(typed, "product_ids")})
      refute html(edit) =~ ~s(name="promotion[product_ids][]")
    end

    test "is saved, listed and opened again" do
      product = product_fixture()
      admin = admin()
      name = "Promo #{System.unique_integer([:positive])}"

      typed =
        form_params(%{
          "name" => name,
          "kind" => "buy_get",
          "buy_quantity" => "3",
          "free_quantity" => "1"
        })
        |> Map.delete("value")

      socket =
        PromotionLive.Index
        |> mount_live(admin, action: :new)
        |> event("product_search", %{"q" => product.sku})
        |> event("add_product", %{"id" => product.id})
        |> change(typed)
        |> event("save", %{"promotion" => typed})

      assert live_redirect(socket) == "/admin/promotions"
      assert html(socket) =~ "Beli 3 gratis 1"

      assert %{promotion: promotion} =
               Enum.find(Promotions.list_promotions(), &(&1.promotion.name == name))

      assert {promotion.kind, promotion.buy_quantity, promotion.free_quantity} ==
               {"buy_get", 3, 1}

      edit =
        mount_live(PromotionLive.Index, admin,
          action: :edit,
          params: %{"id" => "#{promotion.id}"}
        )

      assert field(edit, "buy_quantity") =~ ~s(value="3")
      assert field(edit, "free_quantity") =~ ~s(value="1")
      # Its value is 0, which isn't something to start a percent one with.
      edit = change(edit, Map.put(typed, "kind", "percent"))
      refute field(edit, "value") =~ ~s(value="0")
    end

    test "more free than bought stays on the form and says why" do
      product = product_fixture()

      typed =
        form_params(%{"kind" => "buy_get", "buy_quantity" => "1", "free_quantity" => "2"})

      socket =
        PromotionLive.Index
        |> mount_live(admin(), action: :new)
        |> event("product_search", %{"q" => product.sku})
        |> event("add_product", %{"id" => product.id})
        |> change(typed)
        |> event("save", %{"promotion" => typed})

      assert is_nil(live_redirect(socket))
      assert html(socket) =~ "tidak boleh lebih banyak dari jumlah beli"
      assert field(socket, "free_quantity") =~ ~s(value="2")
    end
  end

  describe "minimum spend" do
    # The part of the page a text is in: hidden or not.
    defp shows?(socket, part) do
      [tag] = Regex.run(~r{<[a-z]+[^>]*id="#{part}"[^>]*>}, html(socket))
      not (tag =~ ~r/ hidden(\s|>|=)/)
    end

    defp spend_params(extra),
      do: form_params(Map.merge(%{"kind" => "spend_amount", "min_spend" => ""}, extra))

    test "its fields are shown, products and categories aren't" do
      category_fixture()
      socket = mount_live(PromotionLive.Index, admin(), action: :new)

      assert html(socket) =~ "Minimal belanja, potong Rp"
      assert html(socket) =~ "Minimal belanja, potong %"
      refute field(socket, "min_spend")
      assert shows?(socket, "promotion-products")
      assert shows?(socket, "promotion-categories")

      rupiah = change(socket, form_params(%{"kind" => "spend_amount"}))
      assert field(rupiah, "min_spend")
      assert field(rupiah, "value")
      refute field(rupiah, "max_discount")

      percent = change(socket, form_params(%{"kind" => "spend_percent"}))
      assert field(percent, "min_spend")
      assert field(percent, "value")
      assert field(percent, "max_discount")
      assert html(percent) =~ "Maksimal potongan (boleh kosong)"

      for spending <- [rupiah, percent] do
        refute shows?(spending, "promotion-products")
        refute shows?(spending, "promotion-categories")
        refute field(spending, "buy_quantity")
        # Nothing was sent yet, so nothing is wrong yet.
        refute html(spending) =~ "wajib diisi"
      end
    end

    # A saved one: what its row has must not win from what is on the form.
    test "nothing picked or typed is lost when the kind changes and back" do
      product = product_fixture(name: "Teh Contoh")
      [saved, other] = [category_fixture(), category_fixture()]

      promotion =
        promotion_fixture(%{product_ids: [product.id], category_ids: [saved.id], value: "10"})

      ticked = fn socket ->
        for category <- [saved, other],
            html(socket) =~
              ~r{<input[^>]*name="promotion\[category_ids\]\[\]"[^>]*value="#{category.id}"[^>]* checked},
            do: category.id
      end

      typed =
        form_params(%{"value" => "12,5", "category_ids" => ["#{saved.id}", "#{other.id}"]})

      socket =
        PromotionLive.Index
        |> mount_live(admin(), action: :edit, params: %{"id" => "#{promotion.id}"})
        |> change(typed)
        |> change(Map.put(typed, "kind", "spend_percent"))

      assert ticked.(socket) == [saved.id, other.id]

      spending =
        Map.merge(typed, %{
          "kind" => "spend_percent",
          "min_spend" => "100.000",
          "max_discount" => "20.000"
        })

      socket = socket |> change(spending) |> change(Map.put(spending, "kind", "percent"))

      assert field(socket, "value") =~ ~s(value="12,5")
      assert ticked.(socket) == [saved.id, other.id]
      assert html(socket) =~ ~s(aria-label="Hapus Teh Contoh")

      socket = change(socket, Map.put(typed, "kind", "spend_percent"))
      assert field(socket, "min_spend") =~ ~s(value="100.000")
      assert field(socket, "max_discount") =~ ~s(value="20.000")

      # None ticked any more: a form then sends nothing for them.
      assert socket |> change(Map.delete(typed, "category_ids")) |> ticked.() == []
    end

    test "is saved, listed and opened again" do
      admin = admin()

      for {typed, stored, offer} <- [
            {%{"min_spend" => "100.000", "value" => "10.000"}, {100_000, "10000", nil},
             "Belanja Rp 100.000 potong Rp 10.000"},
            {%{
               "kind" => "spend_percent",
               "min_spend" => "200.000",
               "value" => "2,5",
               "max_discount" => "20.000"
             }, {200_000, "2.5", 20_000}, "Belanja Rp 200.000 potong 2,5% (maks. Rp 20.000)"},
            {%{
               "kind" => "spend_percent",
               "min_spend" => "300.000",
               "value" => "5",
               "max_discount" => ""
             }, {300_000, "5", nil}, "Belanja Rp 300.000 potong 5%"}
          ] do
        params = spend_params(typed)

        socket =
          PromotionLive.Index
          |> mount_live(admin, action: :new)
          |> change(params)
          |> event("save", %{"promotion" => params})

        assert live_redirect(socket) == "/admin/promotions"

        [_, row] = String.split(html(socket), params["name"], parts: 2)
        [row | _] = String.split(row, "</tr>", parts: 2)
        assert row =~ offer
        assert row =~ "Semua barang"

        assert %{promotion: promotion} =
                 Enum.find(Promotions.list_promotions(), &(&1.promotion.name == params["name"]))

        {min_spend, value, most} = stored
        assert Decimal.equal?(promotion.min_spend, min_spend)
        assert Decimal.equal?(promotion.value, value)

        if most,
          do: assert(Decimal.equal?(promotion.max_discount, most)),
          else: assert(promotion.max_discount == nil)

        edit =
          mount_live(PromotionLive.Index, admin,
            action: :edit,
            params: %{"id" => "#{promotion.id}"}
          )

        for {key, text} <- typed, key != "kind" do
          assert field(edit, key) =~ ~s(value="#{text}")
        end
      end
    end

    test "an unclear amount is refused and named, not read as another" do
      admin = admin()

      for {typed, message} <- [
            {%{"min_spend" => "100,000.00", "value" => "10.000"},
             "Minimal belanja: tulis seperti 1.500.000."},
            {%{"min_spend" => "100.000", "value" => "10,000.00"},
             "Potongan: tulis seperti 1.500.000."},
            {%{
               "kind" => "spend_percent",
               "min_spend" => "100.000",
               "value" => "10",
               "max_discount" => "20,000.00"
             }, "Maksimal potongan: tulis seperti 1.500.000."}
          ] do
        params = spend_params(typed)

        socket =
          PromotionLive.Index
          |> mount_live(admin, action: :new)
          |> change(params)
          |> event("save", %{"promotion" => params})

        assert flash(socket, :error) == message
        assert is_nil(live_redirect(socket))
        assert field(socket, "min_spend") =~ ~s(value="#{typed["min_spend"]}")
        refute Enum.any?(Promotions.list_promotions(), &(&1.promotion.name == params["name"]))
      end
    end

    test "as much off as there is to spend stays on the form and says why" do
      params = spend_params(%{"min_spend" => "10.000", "value" => "100.000"})

      socket =
        PromotionLive.Index
        |> mount_live(admin(), action: :new)
        |> change(params)
        |> event("save", %{"promotion" => params})

      assert is_nil(live_redirect(socket))
      assert html(socket) =~ "harus lebih kecil dari minimal belanja"
      assert field(socket, "min_spend") =~ ~s(value="10.000")
      assert field(socket, "value") =~ ~s(value="100.000")

      empty = spend_params(%{"value" => "10.000"})
      assert socket |> event("save", %{"promotion" => empty}) |> html() =~ "wajib diisi"
    end

    test "what is wrong with a value is said in Indonesian" do
      socket = mount_live(PromotionLive.Index, admin(), action: :new)

      for {typed, message} <- [
            {%{"kind" => "spend_percent", "value" => "110"}, "paling banyak 100"},
            {%{"kind" => "spend_percent", "value" => "0"}, "harus lebih dari 0"},
            {%{"kind" => "spend_amount", "value" => ""}, "wajib diisi"}
          ] do
        params = spend_params(Map.put(typed, "min_spend", "100.000"))
        assert socket |> event("save", %{"promotion" => params}) |> html() =~ message
      end
    end

    test "after a lost connection its fields are there again" do
      params =
        spend_params(%{
          "kind" => "spend_percent",
          "min_spend" => "100.000",
          "value" => "10",
          "max_discount" => "20.000"
        })

      socket =
        PromotionLive.Index
        |> mount_live(admin(), action: :new)
        |> event("recover", %{"promotion" => params})

      for key <- ~w(min_spend value max_discount),
          do: assert(field(socket, key) =~ ~s(value="#{params[key]}"))

      refute shows?(socket, "promotion-products")
    end
  end

  test "a promotion without a target stays on the form" do
    socket =
      PromotionLive.Index
      |> mount_live(admin(), action: :new)
      |> event("save", %{
        "promotion" => %{"name" => "Kosong", "kind" => "percent", "value" => "5"}
      })

    assert is_nil(live_redirect(socket))
    assert html(socket) =~ "pilih minimal satu produk atau kategori"
  end

  test "turning a promotion off, and the cashier discount limit" do
    promotion = promotion_fixture()
    admin = admin()

    socket =
      PromotionLive.Index
      |> mount_live(admin)
      |> event("toggle_active", %{"id" => promotion.id})

    refute Promotions.get_promotion!(promotion.id).active
    assert html(socket) =~ "Nonaktif"

    assert html(socket) =~ "% dari subtotal setelah promo"
    event(socket, "save_limit", %{"limit" => "10"})

    assert Decimal.equal?(
             Promotions.cashier_discount_limit(admin.organization_id),
             Decimal.new(10)
           )
  end

  test "the sales report shows what promotions took off" do
    user = user_on_shift_fixture()
    product = product_fixture(price: Decimal.new("10000"), stock: 5)
    promotion = promotion_fixture(%{product_ids: [product.id]})

    {:ok, _} =
      Sales.create_sale(user, [%{product_id: product.id, quantity: 1}], %{amount_paid: "9000"})

    html = ZahlungsWeb.ReportLive.Index |> mount_live(admin()) |> html()

    assert html =~ "Potongan promo"
    assert html =~ promotion.name
    assert html =~ "Rp 1.000,00"
  end
end
