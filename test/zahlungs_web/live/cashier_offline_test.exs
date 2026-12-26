defmodule ZahlungsWeb.CashierOfflineTest do
  @moduledoc """
  What the page carries for a lost connection. Showing and locking it is CSS on
  LiveView's own classes, and the hook is JavaScript: both checked in the browser.
  """
  use ZahlungsWeb.ConnCase, async: true

  import Zahlungs.AccountsFixtures
  import Zahlungs.CatalogFixtures
  import Zahlungs.ShiftsFixtures
  import ZahlungsWeb.LiveDriver

  alias ZahlungsWeb.CashierLive

  defp buttons(html),
    do: ~r/<(?:button|a)\b[^>]*>.*?<\/(?:button|a)>/s |> Regex.scan(html) |> List.flatten()

  defp locked?(html, text) do
    found = Enum.filter(buttons(html), &(&1 =~ text))
    assert found != [], "no button with #{text}"
    Enum.all?(found, &(&1 =~ ~r/^<\w+[^>]*class="[^"]*offline-lock/))
  end

  test "every page says when the connection is lost", %{conn: conn} do
    response = conn |> log_in_user(user_fixture()) |> get("/cashier") |> html_response(200)
    assert response =~ ~r/class="offline-banner"[^>]*>\s*Koneksi terputus — menyambung ulang…/
  end

  test "the cashier screen carries the cart keeper, the note and the locks" do
    user = user_on_shift_fixture()
    product = product_fixture(name: "Molto", price: Decimal.new("1000"))

    socket =
      CashierLive
      |> mount_live(user)
      |> event("scan", %{"q" => product.sku})
      |> event("set_amount_paid", %{"value" => "1000"})

    html = html(socket)

    assert html =~ ~r/id="cart-keeper"[^>]*phx-hook="CartKeeper"[^>]*data-user-id="#{user.id}"/

    assert html =~
             "Keranjang aman di tablet ini. Tunggu tersambung sebelum menerima pembayaran."

    for text <-
          ["Complete sale", "Uang pas", "data-quick-cash", "Molto", "Kurangi", "Tambah"] ++
            ["remove", "Tunda"],
        do: assert(locked?(html, text), text)

    assert socket |> event("review_checkout") |> html() |> locked?("Ya, selesaikan")
    held = socket |> event("hold", %{"note" => ""}) |> event("toggle_held") |> html()
    assert locked?(held, "Lanjutkan")
  end

  test "the amount paid is drawn with what the server has" do
    user = user_on_shift_fixture()

    html =
      CashierLive
      |> mount_live(user)
      |> event("set_amount_paid", %{"value" => "50000"})
      |> event("set_payment_method", %{"method" => "qris"})
      |> event("set_payment_method", %{"method" => "cash"})
      |> html()

    assert [tag] = Regex.run(~r/<input[^>]*id="amount-paid"[^>]*>/, html)
    assert tag =~ ~s(value="50.000")
  end
end
