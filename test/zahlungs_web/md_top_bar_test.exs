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

    assert current(conn, "/sales") == ["Sales"]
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
end
