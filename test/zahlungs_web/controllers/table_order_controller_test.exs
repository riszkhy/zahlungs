defmodule ZahlungsWeb.TableOrderControllerTest do
  @moduledoc "The public order page of a table (`/m/:token`), no login."
  # Not async: writing tables takes gap locks on dining_tables that the
  # sandbox holds until the test ends, which stalls a parallel table test.
  use ZahlungsWeb.ConnCase, async: false

  import Ecto.Query
  import Zahlungs.AccountsFixtures
  import Zahlungs.CatalogFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.Tables
  alias Zahlungs.TableOrders.Order

  setup do
    {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
    store = coffee_store_fixture(%{name: "Kedai Contoh"})
    {:ok, _} = Tables.set_count(admin, store, 2)
    [one, two] = Tables.list(store)
    cashier = user_on_shift_fixture(%{store_id: store.id})

    menu =
      product_fixture(%{kind: "menu", stock: 0, name: "Kopi Susu", price: Decimal.new("18000")})

    goods = product_fixture(%{name: "Air Mineral Contoh"})
    n = System.unique_integer([:positive])
    ip = {10, rem(div(n, 65_536), 256), rem(div(n, 256), 256), rem(n, 256)}

    %{store: store, one: one, two: two, cashier: cashier, menu: menu, goods: goods, ip: ip}
  end

  defp from_ip(conn, ip), do: %{conn | remote_ip: ip}

  test "shows the store, the table and its menu", %{conn: conn} = ctx do
    html = conn |> get("/m/#{ctx.two.token}") |> html_response(200)
    assert html =~ "Kedai Contoh"
    assert html =~ "Meja 2"
    assert html =~ "Kopi Susu"
    refute html =~ "Air Mineral Contoh"
    assert html =~ ~s(name="items[#{ctx.menu.id}][quantity]")
  end

  test "an item in a buy X get Y promotion says so, at its full price", %{conn: conn} = ctx do
    teh = product_fixture(%{kind: "menu", stock: 0, name: "Es Teh", price: Decimal.new("8000")})
    Zahlungs.PromotionsFixtures.buy_get_fixture(2, 1, %{product_ids: [ctx.menu.id]})

    html = conn |> get("/m/#{ctx.two.token}") |> html_response(200)

    [_, kopi] = Regex.run(~r{<li id="menu-#{ctx.menu.id}"(.*?)</li>}s, html)
    [_, other] = Regex.run(~r{<li id="menu-#{teh.id}"(.*?)</li>}s, html)

    assert kopi =~ "Beli 2 gratis 1"
    assert kopi =~ "Rp 18.000,00"
    refute other =~ "gratis"
    assert other =~ "Rp 8.000,00"
  end

  test "a minimum spend is said once, above the menu, whose prices don't have it",
       %{conn: conn} = ctx do
    import Zahlungs.PromotionsFixtures

    product_fixture(%{kind: "menu", stock: 0, name: "Es Teh", price: Decimal.new("8000")})
    page = fn -> conn |> get("/m/#{ctx.two.token}") |> html_response(200) end

    refute page.() =~ "potong"

    elsewhere = coffee_store_fixture()
    spend_fixture("30000", "3000", %{all_stores: false, store_ids: [elsewhere.id]})
    refute page.() =~ "potong"

    spend_fixture("200000", "10%", %{max_discount: "25000"})
    spend_fixture("10000", "1000")
    spend_fixture("10000", "1000")
    html = page.()

    [above, menu] = String.split(html, ~s(<li id="menu-), parts: 2)

    assert [_, offers] =
             String.split(above, "Belanja Rp 10.000 potong Rp 1.000")

    assert offers =~ "Belanja Rp 200.000 potong 10% (maks. Rp 25.000)"
    refute menu =~ "potong"
    assert menu =~ "Rp 18.000,00"
    assert menu =~ "Rp 8.000,00"

    Zahlungs.Shifts.close_shift(Zahlungs.Shifts.current_shift(ctx.cashier), "0")
    refute page.() =~ "potong"
  end

  test "closed when no cashier has a shift open", %{conn: conn} = ctx do
    Zahlungs.Shifts.close_shift(Zahlungs.Shifts.current_shift(ctx.cashier), "0")
    html = conn |> get("/m/#{ctx.two.token}") |> html_response(200)
    assert html =~ "Kedai sedang tutup"
    refute html =~ ~s(name="items[)
  end

  test "an unknown token is a 404 page", %{conn: conn} do
    assert conn |> get("/m/nope") |> html_response(404) =~ "QR ini tidak berlaku"
  end

  test "sending places the order and says where to pay", %{conn: conn} = ctx do
    conn =
      conn
      |> from_ip(ctx.ip)
      |> post("/m/#{ctx.two.token}", %{
        "name" => "Budi",
        "items" => %{"#{ctx.menu.id}" => "2"}
      })

    assert redirected_to(conn) == "/m/#{ctx.two.token}"

    assert Phoenix.Flash.get(conn.assigns.flash, :info) ==
             "Pesanan terkirim. Silakan bayar di kasir: sebut nama Budi, meja 2."

    assert [%{customer_name: "Budi", table_number: 2}] =
             Zahlungs.Repo.all(from o in Order, where: o.store_id == ^ctx.store.id)
  end

  test "a refused order shows why and keeps the name", %{conn: conn} = ctx do
    html =
      conn
      |> from_ip(ctx.ip)
      |> post("/m/#{ctx.two.token}", %{"name" => "Budi", "items" => %{}})
      |> html_response(200)

    assert html =~ "Pilih minimal satu menu."
    assert html =~ ~s(value="Budi")
  end

  test "the limit is per table: a shop's shared address still serves the other tables",
       %{conn: conn} = ctx do
    for _ <- 1..10 do
      conn |> from_ip(ctx.ip) |> post("/m/#{ctx.one.token}", %{"name" => "Budi", "items" => %{}})
    end

    conn =
      build_conn()
      |> from_ip(ctx.ip)
      |> post("/m/#{ctx.two.token}", %{"name" => "Sari", "items" => %{"#{ctx.menu.id}" => "1"}})

    assert redirected_to(conn) == "/m/#{ctx.two.token}"
  end

  test "the 11th order from one address in the window is refused", %{conn: conn} = ctx do
    for _ <- 1..10 do
      conn |> from_ip(ctx.ip) |> post("/m/#{ctx.two.token}", %{"name" => "Budi", "items" => %{}})
    end

    html =
      build_conn()
      |> from_ip(ctx.ip)
      |> post("/m/#{ctx.two.token}", %{"name" => "Budi", "items" => %{"#{ctx.menu.id}" => "1"}})
      |> html_response(429)

    assert html =~ "Terlalu banyak pesanan. Coba lagi sebentar lagi."
    assert Zahlungs.Repo.all(from o in Order, where: o.store_id == ^ctx.store.id) == []
  end
end
