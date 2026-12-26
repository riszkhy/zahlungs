defmodule ZahlungsWeb.HomeKedaiTest do
  @moduledoc "Home in a coffee store: waiting table orders and the cashier's shortcuts."
  # Not async: writing tables takes gap locks on dining_tables that the
  # sandbox holds until the test ends, which stalls a parallel table test.
  use ZahlungsWeb.ConnCase, async: false

  import Ecto.Query, only: [from: 2]
  import Zahlungs.AccountsFixtures
  import Zahlungs.CatalogFixtures
  import Zahlungs.ServicesFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{Tables, TableOrders}

  setup do
    {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
    store = coffee_store_fixture(%{name: "Kedai Contoh"})
    {:ok, _} = Tables.set_count(admin, store, 2)
    [one, _] = Tables.list(store)
    cashier = user_on_shift_fixture(%{store_id: store.id})

    menu =
      product_fixture(%{kind: "menu", stock: 0, name: "Kopi Susu", price: Decimal.new("18000")})

    %{admin: admin, store: store, one: one, cashier: cashier, menu: menu}
  end

  defp place(ctx), do: TableOrders.place(ctx.one.token, "Budi", %{"#{ctx.menu.id}" => 1})

  # The shortcuts' labels and links, in order.
  defp shortcuts(conn, user) do
    response = conn |> log_in_user(user) |> get("/home") |> html_response(200)
    [nav] = Regex.run(~r{<nav[^>]*id="cashier-shortcuts".*?</nav>}s, response)

    Regex.scan(~r{<a[^>]*href="([^"]+)"[^>]*>\s*(.*?)\s*</a>}s, nav)
    |> Enum.map(fn [_, href, label] -> {String.trim(label), href} end)
  end

  describe "Layar barista in the menu" do
    defp in_menu?(conn, user) do
      response = conn |> log_in_user(user) |> get("/shifts") |> html_response(200)
      [drawer] = Regex.run(~r/<aside[^>]*id="menu-drawer".*?<\/aside>/s, response)
      drawer =~ ~r{href="/barista"[^>]*>\s*Layar barista}
    end

    test "for a coffee store's cashier and an admin with a coffee store", %{conn: conn} = ctx do
      assert in_menu?(conn, ctx.cashier)
      assert in_menu?(conn, ctx.admin)
    end

    test "not for a retail store's cashier, nor an admin with retail stores only",
         %{conn: conn} do
      refute in_menu?(conn, user_fixture())

      in_org(organization_fixture(), fn ->
        {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
        refute in_menu?(conn, admin)
      end)
    end
  end

  describe "cashier shortcuts" do
    test "a coffee cashier without a deposit account: Kasir, Pesanan meja (1), Penjualan",
         %{conn: conn} = ctx do
      {:ok, _} = place(ctx)

      assert shortcuts(conn, ctx.cashier) == [
               {"Kasir", "/cashier"},
               {"Pesanan meja (1)", "/cashier?pesanan=1"},
               {"Layar barista", "/barista"},
               {"Penjualan", "/sales"}
             ]
    end

    test "a coffee cashier whose store has a deposit account also gets the services",
         %{conn: conn} = ctx do
      assign_account(ctx.store, deposit_account_fixture())

      assert shortcuts(conn, ctx.cashier) == [
               {"Kasir", "/cashier"},
               {"Pesanan meja (0)", "/cashier?pesanan=1"},
               {"Layar barista", "/barista"},
               {"Layanan", "/services"},
               {"Riwayat layanan", "/services/history"},
               {"Komisi saya", "/commissions"}
             ]
    end

    test "a retail cashier without a deposit account: Kasir, Penjualan", %{conn: conn} do
      assert shortcuts(conn, user_fixture()) == [
               {"Kasir", "/cashier"},
               {"Penjualan", "/sales"}
             ]
    end

    test "a deactivated deposit account counts as none", %{conn: conn} = ctx do
      account = deposit_account_fixture()
      assign_account(ctx.store, account)
      change_deposit_account(account, %{active: false})

      labels = conn |> shortcuts(ctx.cashier) |> Enum.map(&elem(&1, 0))
      assert "Penjualan" in labels
      refute "Layanan" in labels
    end
  end

  describe "an admin's Perlu tindakan" do
    defp coffee_admin(ctx) do
      {:ok, admin} =
        Zahlungs.Accounts.set_user_role(user_fixture(%{store_id: ctx.store.id}), "admin")

      admin
    end

    defp needs_action(conn, admin) do
      response = conn |> log_in_user(admin) |> get("/home") |> html_response(200)

      case Regex.run(~r{<section[^>]*id="needs-action".*?</section>}s, response) do
        [section] -> section
        nil -> flunk("no needs-action section")
      end
    end

    test "admin sees waiting table orders first in Perlu tindakan", %{conn: conn} = ctx do
      {:ok, _} = place(ctx)
      section = needs_action(conn, coffee_admin(ctx))

      assert section =~ "Pesanan meja menunggu"
      assert section =~ ~s(href="/cashier?pesanan=1")
      refute section =~ "terlama"

      [first_row | _] = Regex.scan(~r{<li.*?</li>}s, section) |> Enum.map(&hd/1)
      assert first_row =~ "Pesanan meja menunggu"
      assert first_row =~ ~r{>\s*1\s*<}
    end

    test "a long wait shows the oldest", %{conn: conn} = ctx do
      {:ok, order} = place(ctx)

      Zahlungs.Repo.update_all(
        from(o in Zahlungs.TableOrders.Order, where: o.id == ^order.id),
        set: [inserted_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -15 * 60 - 5)]
      )

      assert needs_action(conn, coffee_admin(ctx)) =~ "terlama 15 mnt"
    end

    test "a retail store never shows the row", %{conn: conn} = ctx do
      response = conn |> log_in_user(ctx.admin) |> get("/home") |> html_response(200)
      refute response =~ "Pesanan meja"
    end
  end

  describe "live counts" do
    import ZahlungsWeb.LiveDriver

    test "the counts follow new orders", ctx do
      cashier_home = mount_live(ZahlungsWeb.HomeLive, ctx.cashier, connected: true)

      admin_home =
        mount_live(ZahlungsWeb.HomeLive, ctx.admin, store: ctx.store.id, connected: true)

      assert cashier_home.assigns.table_orders_waiting == 0

      {:ok, _} = place(ctx)
      assert_receive {:table_orders_changed, store_id} = message
      assert store_id == ctx.store.id

      cashier_home = info(cashier_home, message)
      assert cashier_home.assigns.table_orders_waiting == 1
      assert html(cashier_home) =~ "Pesanan meja (1)"

      admin_home = info(admin_home, message)
      assert admin_home.assigns.overview.actions[:table_orders] == 1
      assert html(admin_home) =~ "Pesanan meja menunggu"
    end

    test "the long wait shows up on an open page without a new order", ctx do
      {:ok, order} = place(ctx)

      admin_home =
        mount_live(ZahlungsWeb.HomeLive, ctx.admin, store: ctx.store.id, connected: true)

      refute html(admin_home) =~ "terlama"

      Zahlungs.Repo.update_all(
        from(o in Zahlungs.TableOrders.Order, where: o.id == ^order.id),
        set: [inserted_at: NaiveDateTime.add(NaiveDateTime.utc_now(), -15 * 60 - 5)]
      )

      assert html(info(admin_home, :table_orders_tick)) =~ "terlama 15 mnt"
    end
  end

  describe "Terlaris hari ini" do
    defp top_today(conn, admin) do
      response = conn |> log_in_user(admin) |> get("/home") |> html_response(200)

      case Regex.run(~r{<section[^>]*id="top-today".*?</section>}s, response) do
        [section] -> section
        nil -> nil
      end
    end

    test "a coffee admin sees today's best sellers", %{conn: conn} = ctx do
      {:ok, _} =
        Zahlungs.Sales.create_sale(ctx.cashier, [%{product_id: ctx.menu.id, quantity: 2}], %{
          amount_paid: "100000"
        })

      section = top_today(conn, coffee_admin(ctx))

      assert section =~ "Terlaris hari ini"
      assert section =~ "Kopi Susu"
      assert section =~ "2×"
      assert section =~ ~s(href="/reports/sales")
    end

    test "no sale yet", %{conn: conn} = ctx do
      assert top_today(conn, coffee_admin(ctx)) =~ "Belum ada penjualan hari ini."
    end

    test "a retail admin has no such section", %{conn: conn} = ctx do
      assert top_today(conn, ctx.admin) == nil
    end
  end

  describe "Siapkan pesan meja" do
    import ZahlungsWeb.LiveDriver
    alias ZahlungsWeb.HomeLive

    test "a coffee admin sees the card for a store without tables", ctx do
      fresh = coffee_store_fixture(%{name: "Kedai Baru"})
      page = html(mount_live(HomeLive, ctx.admin, store: fresh.id))

      assert page =~ ~s(id="table-setup")
      assert page =~ "Siapkan pesan meja"
      assert page =~ "Kedai Baru belum punya meja"
      assert page =~ ~s(href="/admin/stores/#{fresh.id}/tables")
      assert page =~ "Tidak pakai pesan meja"
    end

    test "no card once the store has tables", ctx do
      refute html(mount_live(HomeLive, ctx.admin, store: ctx.store.id)) =~ ~s(id="table-setup")
    end

    test "Tidak pakai pesan meja hides it for good", ctx do
      for id_of <- [&"#{&1.id}", & &1.id] do
        fresh = coffee_store_fixture()
        view = mount_live(HomeLive, ctx.admin, store: fresh.id)
        assert html(view) =~ ~s(id="table-setup")

        view = event(view, "skip_table_setup", %{"id" => id_of.(fresh)})
        refute html(view) =~ ~s(id="table-setup")
        refute html(mount_live(HomeLive, ctx.admin, store: fresh.id)) =~ ~s(id="table-setup")
      end
    end

    test "a cashier's home has no card", %{conn: conn} = ctx do
      Zahlungs.Repo.update_all(
        from(s in Zahlungs.Stores.Store, where: s.id == ^ctx.store.id),
        set: [table_count: 0]
      )

      response = conn |> log_in_user(ctx.cashier) |> get("/home") |> html_response(200)
      refute response =~ ~s(id="table-setup")
    end
  end

  describe "Menu aktif" do
    import ZahlungsWeb.LiveDriver
    alias ZahlungsWeb.HomeLive

    # The card's own markup, from its id to its closing tag.
    defp card(page) do
      [card] = Regex.run(~r{<a[^>]*id="card-products".*?</a>}s, page)
      card
    end

    test "a coffee admin counts the menu and notes the goods", ctx do
      product_fixture(%{kind: "goods", name: "Gelas Contoh"})
      scope = Zahlungs.Scope.for_user(ctx.admin, ctx.store.id)
      menu = Zahlungs.Catalog.count_products(scope, active: true, kind: "menu")
      goods = Zahlungs.Catalog.count_products(scope, active: true, kind: "goods")
      assert goods > 0

      card = card(html(mount_live(HomeLive, ctx.admin, store: ctx.store.id)))

      assert card =~ "Menu aktif"
      refute card =~ "Produk aktif"
      assert card =~ ~r{>\s*#{menu}\s*<}
      assert card =~ "+ #{goods} barang"
      assert card =~ ~s(href="/products")
    end

    test "a retail admin still sees every active product", ctx do
      scope = Zahlungs.Scope.for_user(ctx.admin, default_store().id)
      all = Zahlungs.Catalog.count_products(scope, active: true)

      card = card(html(mount_live(HomeLive, ctx.admin, store: default_store().id)))

      assert card =~ "Produk aktif"
      refute card =~ "Menu aktif"
      refute card =~ "barang"
      assert card =~ ~r{>\s*#{all}\s*<}
    end
  end
end
