defmodule ZahlungsWeb.HomeKedaiTest do
  @moduledoc "Home in a coffee store: waiting table orders and the cashier's shortcuts."
  # Not async: writing tables takes gap locks on dining_tables that the
  # sandbox holds until the test ends, which stalls a parallel table test.
  use ZahlungsWeb.ConnCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.CatalogFixtures
  import Zahlungs.ServicesFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{Deposits, Tables, TableOrders}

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

  describe "cashier shortcuts" do
    test "a coffee cashier without a deposit account: Kasir, Pesanan meja (1), Penjualan",
         %{conn: conn} = ctx do
      {:ok, _} = place(ctx)

      assert shortcuts(conn, ctx.cashier) == [
               {"Kasir", "/cashier"},
               {"Pesanan meja (1)", "/cashier?pesanan=1"},
               {"Penjualan", "/sales"}
             ]
    end

    test "a coffee cashier whose store has a deposit account also gets the services",
         %{conn: conn} = ctx do
      assign_account(ctx.store, deposit_account_fixture())

      assert shortcuts(conn, ctx.cashier) == [
               {"Kasir", "/cashier"},
               {"Pesanan meja (0)", "/cashier?pesanan=1"},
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
      {:ok, _} = Deposits.update_account(account, %{active: false})

      labels = conn |> shortcuts(ctx.cashier) |> Enum.map(&elem(&1, 0))
      assert "Penjualan" in labels
      refute "Layanan" in labels
    end
  end
end
