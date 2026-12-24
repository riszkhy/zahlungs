defmodule ZahlungsWeb.OptionGroupLiveTest do
  @moduledoc "Pilihan menu (/products/options) and the menu form's Pilihan section."
  use ZahlungsWeb.ConnCase, async: true

  import Zahlungs.AccountsFixtures
  import Zahlungs.CatalogFixtures
  import Zahlungs.StoresFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Accounts, Catalog, MenuOptions}
  alias ZahlungsWeb.{OptionGroupLive, ProductLive}

  setup do
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    %{admin: admin}
  end

  defp open(ctx, opts \\ []), do: mount_live(OptionGroupLive.Index, ctx.admin, opts)

  # What the browser sends: every row by its key, as the form shows them.
  defp params(attrs) do
    rows =
      for {{name, price, cost}, key} <- Enum.with_index(attrs[:rows] || [], 1), into: %{} do
        {"#{key}", %{"name" => name, "price" => price, "cost" => cost}}
      end

    %{
      "group" =>
        Map.merge(
          %{"name" => attrs[:name] || "Ukuran", "kind" => attrs[:kind] || "one", "rows" => rows},
          attrs[:more] || %{}
        )
    }
  end

  defp names(socket), do: Enum.map(socket.assigns.form.rows, & &1.name)

  describe "who gets in" do
    test "guests log in, cashiers are sent home, admins see it", ctx do
      assert ctx.conn |> get("/products/options") |> redirected_to() == "/users/log_in"

      assert ctx.conn
             |> log_in_user(user_fixture())
             |> get("/products/options")
             |> redirected_to() ==
               "/"

      html = ctx.conn |> log_in_user(ctx.admin) |> get("/products/options") |> html_response(200)
      assert html =~ "Pilihan menu"
      assert html =~ "Belum ada grup pilihan"
    end

    test "the products page links to it only with a coffee store", ctx do
      products = fn ->
        ctx.conn |> log_in_user(ctx.admin) |> get("/products") |> html_response(200)
      end

      refute products.() =~ "/products/options"
      coffee_store_fixture()
      assert products.() =~ "/products/options"
    end
  end

  describe "the list" do
    test "shows each group with its options and how many menu items use it", ctx do
      option_group_fixture(name: "Ukuran", products: [menu_fixture(), menu_fixture()])

      option_group_fixture(
        name: "Tambahan",
        kind: "many",
        options: [%{name: "Oat milk", price: 8000, available: false}]
      )

      html = ctx |> open() |> html()
      assert html =~ "Ukuran"
      assert html =~ "Pilih satu"
      assert html =~ "2 menu"
      assert html =~ "+Rp 5.000"
      assert html =~ "Boleh beberapa"
      assert html =~ "0 menu"
      assert html =~ "Habis"
    end

    test "marks an option sold out and available again, whichever way it was", ctx do
      group = option_group_fixture(name: "Ukuran")
      id = option_id(group, "Besar")
      available = fn -> Enum.at(MenuOptions.get_group!(group.id).options, 1).available end

      socket = ctx |> open() |> event("set_available", %{"id" => id, "available" => false})
      refute available.()
      # A second click on the way says the same thing.
      socket = event(socket, "set_available", %{"id" => id, "available" => false})
      refute available.()
      event(socket, "set_available", %{"id" => id, "available" => true})
      assert available.()
    end

    test "moves a group", ctx do
      [a, _b] = for name <- ~w(Ukuran Gula), do: option_group_fixture(name: name)
      ctx |> open() |> event("move_group", %{"id" => a.id, "to" => "down"})
      assert Enum.map(MenuOptions.list_groups(), & &1.name) == ~w(Gula Ukuran)
    end

    test "deleting asks first and says how many menu items it touches", ctx do
      group = option_group_fixture(name: "Ukuran", products: [menu_fixture(), menu_fixture()])
      socket = open(ctx)

      # Nothing was asked yet.
      event(socket, "confirm_delete")
      assert MenuOptions.any_groups?()

      socket = event(socket, "ask_delete", %{"id" => group.id})
      assert html(socket) =~ "Hapus Ukuran?"
      assert html(socket) =~ "dipasang di 2 menu"
      refute socket |> event("cancel_delete") |> html() =~ "Hapus Ukuran?"
      assert MenuOptions.any_groups?()

      socket = event(socket, "confirm_delete")
      refute MenuOptions.any_groups?()
      assert html(socket) =~ "Belum ada grup pilihan"
    end
  end

  describe "the form" do
    test "adds a group with its options and its menu items", ctx do
      [kopi, teh, _] = for name <- ~w(Kopi Teh Susu), do: menu_fixture(%{name: name})
      product_fixture(%{name: "Air Mineral"})
      socket = open(ctx, action: :new)

      html = html(socket)
      assert html =~ "Kopi"
      refute html =~ "Air Mineral"

      socket = event(socket, "add_row")

      socket =
        event(
          socket,
          "save",
          params(
            rows: [{"Reguler", "", ""}, {"Besar", "5.000", "2.000"}, {"Jumbo", "9.000", ""}],
            more: %{
              "preselected" => "1",
              "product_ids" => ["", "#{kopi.id}", "#{teh.id}"]
            }
          )
        )

      assert live_redirect(socket) == "/products/options"
      assert [group] = MenuOptions.list_groups()
      assert %{name: "Ukuran", kind: "one", menu_count: 2} = group

      assert [
               %{name: "Reguler", preselected: true},
               %{name: "Besar", preselected: false},
               %{name: "Jumbo"}
             ] = group.options

      assert Enum.map(group.options, &Decimal.to_integer(&1.price)) == [0, 5000, 9000]
      assert Enum.map(group.options, &Decimal.to_integer(&1.cost)) == [0, 2000, 0]
    end

    test "an empty row is left out", ctx do
      ctx
      |> open(action: :new)
      |> event("save", params(rows: [{"Reguler", "", ""}, {" ", "", ""}]))

      assert [%{options: [%{name: "Reguler"}]}] = MenuOptions.list_groups()
    end

    test "says what is wrong next to it and keeps what was typed", ctx do
      socket =
        ctx
        |> open(action: :new)
        |> event("save", params(name: "", rows: [{"Reguler", "1500.5", ""}, {"", "-1000", ""}]))

      html = html(socket)
      assert MenuOptions.list_groups() == []
      assert html =~ "tulis seperti 1.500.000"
      assert html =~ "isi tanpa tanda minus"
      assert html =~ ~s(value="1500.5")
      assert html =~ ~s(value="-1000")

      socket =
        event(socket, "save", params(name: "", rows: [{"Reguler", "", ""}, {"reguler", "", ""}]))

      html = html(socket)
      assert html =~ "isi namanya"
      assert html =~ "sudah ada di grup ini"
      assert MenuOptions.list_groups() == []

      empty = ctx |> open(action: :new) |> event("save", params(rows: []))
      assert html(empty) =~ "isi minimal satu pilihan"
    end

    test "rows are added, moved and removed without mixing them up", ctx do
      socket =
        ctx
        |> open(action: :new)
        |> event("change", params(rows: [{"A", "1.000", ""}, {"B", "", ""}]))
        |> event("add_row")
        |> event("change", params(rows: [{"A", "1.000", ""}, {"B", "", ""}, {"C", "3.000", ""}]))

      assert names(socket) == ~w(A B C)
      socket = event(socket, "move_row", %{"key" => "3", "to" => "up"})
      assert names(socket) == ~w(A C B)
      socket = event(socket, "move_row", %{"key" => "1", "to" => "up"})
      assert names(socket) == ~w(A C B)
      socket = event(socket, "remove_row", %{"key" => "1"})
      assert names(socket) == ~w(C B)

      # The browser sends rows by key; the order is the screen's.
      event(
        socket,
        "save",
        %{
          "group" => %{
            "name" => "Ukuran",
            "kind" => "one",
            "rows" => %{
              "2" => %{"name" => "B", "price" => "", "cost" => ""},
              "3" => %{"name" => "C", "price" => "3.000", "cost" => ""}
            }
          }
        }
      )

      assert [%{options: [%{name: "C"} = c, %{name: "B"}]}] = MenuOptions.list_groups()
      assert Decimal.equal?(c.price, 3000)
    end

    test "rows the browser still has come back after a lost connection", ctx do
      rows = for name <- ~w(A B C D), do: {name, "", ""}
      socket = ctx |> open(action: :new) |> event("change", params(rows: rows))
      assert names(socket) == ~w(A B C D)

      # A row added now doesn't take a key that is in use.
      socket = event(socket, "add_row")
      assert socket.assigns.form.rows |> Enum.map(& &1.key) |> Enum.uniq() |> length() == 5

      # One that was removed doesn't come back with what was typed just before.
      socket = event(socket, "remove_row", %{"key" => "2"})
      assert socket |> event("change", params(rows: rows)) |> names() == ["A", "C", "D", ""]
    end

    test "changing a group keeps its options' ids and shows what it has", ctx do
      kopi = menu_fixture(%{name: "Kopi"})

      group =
        option_group_fixture(
          name: "Gula",
          products: [kopi],
          options: [
            %{name: "Normal", preselected: true},
            %{name: "Extra", price: 1000, available: false}
          ]
        )

      socket = open(ctx, action: :edit, params: %{"id" => "#{group.id}"})
      html = html(socket)
      assert html =~ ~s(value="Normal")
      assert html =~ ~s(value="1.000")
      assert MapSet.to_list(socket.assigns.form.product_ids) == [kopi.id]

      event(
        socket,
        "save",
        params(
          name: "Level gula",
          rows: [{"Biasa", "", ""}, {"Extra", "1.000", ""}],
          more: %{"preselected" => "", "product_ids" => [""]}
        )
      )

      assert [saved] = MenuOptions.list_groups()
      assert %{id: id, name: "Level gula", menu_count: 0} = saved
      assert id == group.id
      assert Enum.map(saved.options, & &1.id) == Enum.map(group.options, & &1.id)

      # "Habis" wasn't ticked in what was sent, so it can be had again.
      assert [%{name: "Biasa", preselected: false}, %{available: true}] = saved.options
    end

    test "Pilih semua ticks a category's menu items, and unticks them", ctx do
      coffee = category_fixture(%{name: "Kopi"})
      [a, b] = for _ <- 1..2, do: menu_fixture(%{category_id: coffee.id})
      other = menu_fixture()
      socket = open(ctx, action: :new)
      ticked = fn socket -> socket.assigns.form.product_ids |> Enum.sort() end

      socket =
        event(socket, "change", params(rows: [], more: %{"product_ids" => ["", "#{other.id}"]}))

      socket = event(socket, "tick_category", %{"id" => coffee.id})
      assert ticked.(socket) == [a.id, b.id, other.id]
      assert ticked.(event(socket, "tick_category", %{"id" => coffee.id})) == [other.id]
    end

    test "a group deleted meanwhile, and a role taken away", ctx do
      group = option_group_fixture(name: "Ukuran")
      socket = open(ctx, action: :edit, params: %{"id" => "#{group.id}"})
      :ok = MenuOptions.delete_group(ctx.admin, group.id)
      gone = event(socket, "save", params(rows: [{"Reguler", "", ""}]))
      assert flash(gone, :error) == "Grup ini sudah dihapus."

      {:ok, _} = Accounts.set_user_role(ctx.admin, "cashier")
      refused = event(open(ctx, action: :new), "save", params(rows: [{"Reguler", "", ""}]))
      assert flash(refused, :error) == "Hanya admin yang bisa mengubah pilihan menu."
      assert MenuOptions.list_groups() == []
    end
  end

  describe "the product form" do
    require Phoenix.LiveViewTest

    defp render_form(product) do
      Phoenix.LiveViewTest.render_component(ProductLive.FormComponent,
        id: product.id || :new,
        product: product,
        action: if(product.id, do: :edit, else: :new),
        title: "Produk",
        scope: store_scope(),
        patch: "/products"
      )
    end

    test "shows Pilihan only for a menu item, and only when there are groups" do
      menu = %Catalog.Product{kind: "menu"}
      refute render_form(menu) =~ "option_group_ids"
      group = option_group_fixture(name: "Ukuran")

      html = render_form(menu)
      assert html =~ "option_group_ids"
      assert html =~ "Ukuran"
      refute render_form(%Catalog.Product{kind: "goods"}) =~ "option_group_ids"

      kopi = menu_fixture()
      box = ~r/<input[^>]*value="#{group.id}"[^>]*>/
      refute hd(Regex.run(box, render_form(kopi))) =~ "checked"
      {:ok, _} = Catalog.update_product(store_scope(), kopi, %{}, option_group_ids: [group.id])
      assert hd(Regex.run(box, render_form(kopi))) =~ "checked"
    end

    test "saves the ticked groups; unticking them all takes them away" do
      group = option_group_fixture(name: "Ukuran")
      kopi = menu_fixture(%{name: "Kopi"})
      groups = fn -> Map.get(MenuOptions.groups_for([kopi.id]), kopi.id, []) end

      save = fn ids ->
        {:ok, socket} =
          ProductLive.FormComponent.update(
            %{
              id: kopi.id,
              product: kopi,
              action: :edit,
              title: "Ubah",
              scope: store_scope(),
              patch: "/products"
            },
            %Phoenix.LiveView.Socket{
              assigns: %{__changed__: %{}, flash: %{}, myself: %Phoenix.LiveComponent.CID{cid: 1}}
            }
          )

        params = %{
          "name" => "Kopi",
          "kind" => "menu",
          "price" => "10.000",
          "option_group_ids" => ["" | ids]
        }

        ProductLive.FormComponent.handle_event("save", %{"product" => params}, socket)
      end

      save.(["#{group.id}"])
      assert [%{name: "Ukuran"}] = groups.()
      save.([])
      assert groups.() == []
    end
  end
end
