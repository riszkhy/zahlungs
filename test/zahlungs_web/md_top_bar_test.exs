defmodule ZahlungsWeb.MdTopBarTest do
  use ZahlungsWeb.ConnCase, async: true

  import Zahlungs.AccountsFixtures

  # The label of the one link in the bar marked as the current page.
  defp current(conn, path) do
    html = conn |> get(path) |> html_response(200)
    [nav] = Regex.run(~r/<nav[^>]*id="primary-nav".*?<\/nav>/s, html)

    ~r/<a[^>]*aria-current="page"[^>]*>\s*([^<]*?)\s*<\/a>/s
    |> Regex.scan(nav, capture: :all_but_first)
    |> List.flatten()
  end

  test "the bar marks the page you are on, its sub-pages too", %{conn: conn} do
    conn = log_in_user(conn, user_fixture())

    assert current(conn, "/sales") == ["Penjualan"]
    assert current(conn, "/services") == ["Layanan"]
    assert current(conn, "/services/history") == ["Layanan"]
    assert current(conn, "/home") == []
  end

  test "the top bar uses the MD3 surface, keeps its navigation and menu", %{conn: conn} do
    html = conn |> log_in_user(user_fixture()) |> get("/cashier") |> html_response(200)

    [header | _] = Regex.run(~r/<header[^>]*>/, html)
    assert header =~ "bg-surface-container"
    assert header =~ "text-on-surface"
    refute header =~ "bg-green-700"

    assert html =~ ~s(id="primary-nav")
    assert html =~ ~s(aria-label="Buka menu")
    assert html =~ ~r/class="[^"]*text-primary[^"]*"[^>]*>\s*Zahlungs/
  end

  # The labels of the links in the drawer (`<aside id="menu-drawer">`).
  defp drawer_labels(html) do
    [_, drawer] = Regex.run(~r/<aside[^>]*id="menu-drawer"[^>]*>(.*?)<\/aside>/s, html)

    ~r/<(?:a|button)[^>]*class="[^"]*drawer-link[^"]*"[^>]*>\s*([^<]*?)\s*<\/(?:a|button)>/s
    |> Regex.scan(drawer, capture: :all_but_first)
    |> List.flatten()
  end

  test "the page is marked Indonesian and the menu speaks it", %{conn: conn} do
    admin = Zahlungs.Accounts.set_user_role(user_fixture(), "admin") |> elem(1)
    html = conn |> log_in_user(admin) |> get("/home") |> html_response(200)

    assert html =~ ~s(<html lang="id")

    [nav] = Regex.run(~r/<nav[^>]*id="primary-nav".*?<\/nav>/s, html)
    assert nav =~ "Kasir"
    assert nav =~ "Penjualan"
    assert nav =~ "Shift"
    assert nav =~ "Katalog"

    labels = drawer_labels(html)

    for label <-
          ~w(Beranda Kasir Penjualan Shift Katalog Produk Kategori Pengguna Toko Pemasok Profil Keluar) do
      assert label in labels, "#{label} not in #{inspect(labels)}"
    end

    assert "Laporan penjualan" in labels
    assert "Laporan stok" in labels
    assert "Laporan titipan" in labels

    for english <- ~w(Home Cashier Sales Shifts Catalog Products Categories Users Stores Suppliers
                      Reports Stock Consignment Profile) ++ ["Log out"] do
      refute english in labels, "#{english} still in the menu"
    end
  end
end
