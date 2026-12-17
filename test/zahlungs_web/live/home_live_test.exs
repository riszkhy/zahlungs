defmodule ZahlungsWeb.HomeLiveTest do
  @moduledoc """
  Tests the home dashboard via the disconnected render (`get/2`), and the small
  pure helpers behind its greeting and shift card.
  """
  use ZahlungsWeb.ConnCase, async: true

  import Zahlungs.AccountsFixtures
  import Zahlungs.CatalogFixtures
  import Zahlungs.ShiftsFixtures
  import Ecto.Query, only: [from: 2]

  alias Zahlungs.Sales
  alias ZahlungsWeb.HomeLive

  defp admin_fixture(attrs \\ %{}) do
    {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(attrs), "admin")
    admin
  end

  # The shift card's markup, so a figure is looked for in the card and not
  # anywhere on the page.
  defp shift_card(response) do
    case Regex.run(~r{<section id="shift-card".*?</section>}s, response) do
      [card] -> card
      nil -> nil
    end
  end

  # The opening tag of the summary card with this id: a link or a plain div.
  defp card_tag(response, id) do
    [tag] = Regex.run(~r{<(?:a|div)[^>]*id="#{id}"[^>]*>}, response)
    tag
  end

  # The markup of the `<section>` with this id.
  defp section(response, id) do
    case Regex.run(~r{<section[^>]*id="#{id}".*?</section>}s, response) do
      [section] -> section
      nil -> flunk("no section #{id}")
    end
  end

  defp open_since(shift, at) do
    Zahlungs.Repo.update_all(from(s in Zahlungs.Shifts.Shift, where: s.id == ^shift.id),
      set: [opened_at: at]
    )
  end

  defp sell(user, product, quantity) do
    {:ok, sale} =
      Sales.create_sale(user, [%{product_id: product.id, quantity: quantity}], %{
        amount_paid: "100000"
      })

    sale
  end

  describe "/home" do
    test "redirects guests to the log in page", %{conn: conn} do
      conn = get(conn, "/home")
      assert redirected_to(conn) == "/users/log_in"
    end

    test "greets the user by name and shows the summary cards", %{conn: conn} do
      user = user_fixture(%{name: "Budi Santoso"})
      response = conn |> log_in_user(user) |> get("/home") |> html_response(200)

      assert response =~ "Budi Santoso"
      assert response =~ "Penjualan toko hari ini"
      assert response =~ ~r/<title[^>]*>\s*Beranda/

      # The screen is in Indonesian throughout.
      refute response =~ "Active Products"
      refute response =~ "Low Stock"
      refute response =~ "Quick actions"
      refute response =~ "transaction(s)"
    end

    test "falls back to the email when the user has no name", %{conn: conn} do
      user = user_fixture()
      response = conn |> log_in_user(user) |> get("/home") |> html_response(200)

      assert response =~ user.email
    end

    test "an admin's small cards lead to the screens behind them", %{conn: conn} do
      admin = conn |> log_in_user(admin_fixture()) |> get("/home") |> html_response(200)

      assert card_tag(admin, "card-products") =~ ~s(href="/products")
      assert card_tag(admin, "card-categories") =~ ~s(href="/categories")
    end

    test "the low stock card counts every product, the list shows the lowest five",
         %{conn: conn} do
      for stock <- [0, 1, 2, 3, 4, 5, 5] do
        product_fixture(
          name: "Barang tipis #{stock}-#{System.unique_integer([:positive])}",
          stock: stock
        )
      end

      response = conn |> log_in_user(admin_fixture()) |> get("/home") |> html_response(200)

      needs = section(response, "needs-action")
      assert needs =~ ~s(href="/reports/stock")
      assert needs =~ ~r/>\s*7\s*</

      [list] = Regex.run(~r{<div[^>]*id="low-stock-list".*?</div>}s, response)
      assert length(Regex.scan(~r/<li/, list)) == 5
      assert list =~ "Barang tipis 0-"
      refute list =~ "Barang tipis 5-"
      assert list =~ ~s(href="/reports/stock")
      assert list =~ "Lihat semua (7)"
    end

    test "five or fewer low stock products need no 'see all' link", %{conn: conn} do
      product_fixture(stock: 1)

      response = conn |> log_in_user(admin_fixture()) |> get("/home") |> html_response(200)

      [list] = Regex.run(~r{<div[^>]*id="low-stock-list".*?</div>}s, response)
      refute list =~ "Lihat semua"
    end

    test "an admin's home has today's sales, what needs doing and the open shifts",
         %{conn: conn} do
      cashier = user_on_shift_fixture(%{name: "Sari Kasir"})
      shift = Zahlungs.Shifts.current_shift(cashier)
      open_since(shift, NaiveDateTime.add(NaiveDateTime.utc_now(), -2 * 86_400))

      response = conn |> log_in_user(admin_fixture()) |> get("/home") |> html_response(200)

      assert section(response, "sales-today") =~ "Penjualan hari ini"

      needs = section(response, "needs-action")
      assert needs =~ ~s(href="/shifts")
      assert needs =~ "Shift terbuka lebih dari 24 jam"

      shifts = section(response, "open-shifts")
      assert shifts =~ ~s(href="/shifts/#{shift.id}")
      assert shifts =~ "Sari Kasir"
      assert shifts =~ "lebih dari 24 jam"
    end

    test "nothing to do says so", %{conn: conn} do
      response = conn |> log_in_user(admin_fixture()) |> get("/home") |> html_response(200)

      assert section(response, "needs-action") =~ "Tidak ada yang perlu diurus."
      assert section(response, "open-shifts") =~ "Tidak ada shift yang buka."
    end

    test "all stores lists each store's sales", %{conn: conn} do
      other = Zahlungs.StoresFixtures.store_fixture(%{name: "Toko Contoh Dua"})

      response =
        conn
        |> log_in_user(admin_fixture())
        |> Plug.Test.init_test_session(%{store_id: "all"})
        |> get("/home")
        |> html_response(200)

      sales = section(response, "sales-today")
      assert sales =~ Zahlungs.StoresFixtures.default_store().name
      assert sales =~ other.name
    end

    test "overdue receivables link to the filtered report", %{conn: conn} do
      cashier = user_on_shift_fixture()
      customer = Zahlungs.CustomersFixtures.customer_fixture()
      product = product_fixture(price: Decimal.new("5000"), stock: 10)
      today = Zahlungs.LocalTime.today(Zahlungs.StoresFixtures.default_store())

      {:ok, sale} =
        Sales.create_sale(cashier, [%{product_id: product.id, quantity: 1}], %{
          payment_method: "credit",
          customer_id: customer.id,
          amount_paid: "",
          due_date: Date.add(today, 30)
        })

      Zahlungs.Repo.update_all(from(s in Zahlungs.Sales.Sale, where: s.id == ^sale.id),
        set: [due_date: Date.add(today, -3)]
      )

      response = conn |> log_in_user(admin_fixture()) |> get("/home") |> html_response(200)

      assert section(response, "needs-action") =~ ~s(href="/reports/receivables?overdue=true")
    end

    test "a cashier gets big shortcuts and one sales line", %{conn: conn} do
      response = conn |> log_in_user(user_fixture()) |> get("/home") |> html_response(200)

      [nav] = Regex.run(~r{<nav[^>]*id="cashier-shortcuts".*?</nav>}s, response)

      for path <- ~w(/cashier /services /services/history /commissions) do
        assert nav =~ ~s(href="#{path}")
      end

      assert nav =~ "min-h-12"

      [line] = Regex.run(~r{<p[^>]*id="store-sales".*?</p>}s, response)
      assert line =~ "Penjualan toko hari ini"
      assert line =~ "transaksi"
    end

    test "a cashier never sees the admin sections", %{conn: conn} do
      cashier = user_on_shift_fixture()
      open_since(Zahlungs.Shifts.current_shift(cashier), ~N[2026-01-01 00:00:00])
      product_fixture(stock: 1)

      response = conn |> log_in_user(cashier) |> get("/home") |> html_response(200)

      for id <- ~w(needs-action open-shifts sales-today card-products card-low-stock
                   card-categories low-stock-list) do
        refute response =~ ~s(id="#{id}"), "#{id} shown to a cashier"
      end
    end

    test "shows admin shortcuts only for admins", %{conn: conn} do
      admin_resp = conn |> log_in_user(admin_fixture()) |> get("/home") |> html_response(200)
      assert admin_resp =~ "Kelola produk"
      assert admin_resp =~ "Kelola kategori"

      cashier_resp =
        build_conn() |> log_in_user(user_fixture()) |> get("/home") |> html_response(200)

      refute cashier_resp =~ "Kelola produk"
      refute cashier_resp =~ "Kelola kategori"
    end

    test "an admin taking only cash is pointed to the payment methods", %{conn: conn} do
      admin = admin_fixture()
      hint = "/admin/payment-methods"

      Zahlungs.StoresFixtures.take_only([])
      only_cash = conn |> log_in_user(admin) |> get("/home") |> html_response(200)
      assert only_cash =~ "Baru menerima tunai"
      assert only_cash =~ hint

      cashier = build_conn() |> log_in_user(user_fixture()) |> get("/home") |> html_response(200)
      refute cashier =~ "Baru menerima tunai"

      Zahlungs.StoresFixtures.take_only(["qris"])
      with_qris = build_conn() |> log_in_user(admin) |> get("/home") |> html_response(200)
      refute with_qris =~ "Baru menerima tunai"
    end
  end

  describe "shift card" do
    test "without a shift it says so and sends the cashier to open one", %{conn: conn} do
      response = conn |> log_in_user(user_fixture()) |> get("/home") |> html_response(200)
      card = shift_card(response)

      assert card =~ "Belum ada shift"
      assert card =~ "Buka shift"
      assert card =~ ~s(href="/cashier")
      refute card =~ "Lanjut berjualan"
    end

    test "with an open shift it shows the cashier's own sales in that shift", %{conn: conn} do
      cashier = user_on_shift_fixture()
      colleague = user_on_shift_fixture()
      product = product_fixture(price: Decimal.new("1000"), stock: 50)

      sell(cashier, product, 3)
      sell(colleague, product, 5)

      response = conn |> log_in_user(cashier) |> get("/home") |> html_response(200)
      card = shift_card(response)

      assert card =~ "Shift terbuka"
      assert card =~ "Lanjut berjualan"
      assert card =~ ~s(href="/cashier")
      assert card =~ "Penjualan Anda"
      assert card =~ "Rp 3.000,00"
      assert card =~ "1 transaksi"
      refute card =~ "Belum ada shift"

      # The colleague's sale is in the store's total, not in "Penjualan Anda".
      refute card =~ "Rp 8.000,00"
      assert response =~ "Rp 8.000,00"
    end

    test "a shift left open for days says so, with the date it opened", %{conn: conn} do
      cashier = user_on_shift_fixture()
      shift = Zahlungs.Shifts.current_shift(cashier)
      three_days_ago = NaiveDateTime.add(NaiveDateTime.utc_now(), -3 * 86_400 - 3600)

      Zahlungs.Repo.update_all(
        from(s in Zahlungs.Shifts.Shift, where: s.id == ^shift.id),
        set: [opened_at: three_days_ago]
      )

      card = conn |> log_in_user(cashier) |> get("/home") |> html_response(200) |> shift_card()

      assert card =~ "3 hari 1 jam"
      assert card =~ ~r/sejak \d{1,2} [A-Z][a-z]{2} \d\d:\d\d/
    end

    test "links to the shift's own page", %{conn: conn} do
      cashier = user_on_shift_fixture()
      shift = Zahlungs.Shifts.current_shift(cashier)

      response = conn |> log_in_user(cashier) |> get("/home") |> html_response(200)

      assert shift_card(response) =~ ~s(href="/shifts/#{shift.id}")
    end

    test "an admin looking at all stores is asked to pick one", %{conn: conn} do
      conn =
        conn
        |> log_in_user(admin_fixture())
        |> Plug.Test.init_test_session(%{store_id: "all"})

      response = conn |> get("/home") |> html_response(200)
      card = shift_card(response)

      assert card =~ "Pilih toko"
      refute card =~ "Buka shift"
    end
  end

  describe "greeting/1" do
    test "follows the shop's clock" do
      assert HomeLive.greeting(5) == "Selamat pagi"
      assert HomeLive.greeting(10) == "Selamat pagi"
      assert HomeLive.greeting(11) == "Selamat siang"
      assert HomeLive.greeting(14) == "Selamat siang"
      assert HomeLive.greeting(15) == "Selamat sore"
      assert HomeLive.greeting(17) == "Selamat sore"
      assert HomeLive.greeting(18) == "Selamat malam"
      assert HomeLive.greeting(0) == "Selamat malam"
      assert HomeLive.greeting(4) == "Selamat malam"
    end
  end

  describe "duration_label/1" do
    test "says how long a shift has been open" do
      assert HomeLive.duration_label(0) == "baru saja"
      assert HomeLive.duration_label(59) == "baru saja"
      assert HomeLive.duration_label(60) == "1 mnt"
      assert HomeLive.duration_label(45 * 60) == "45 mnt"
      assert HomeLive.duration_label(60 * 60) == "1 jam"
      assert HomeLive.duration_label(3 * 3600 + 40 * 60) == "3 jam 40 mnt"
      assert HomeLive.duration_label(24 * 3600) == "1 hari"
      assert HomeLive.duration_label(26 * 3600 + 15 * 60) == "1 hari 2 jam"
      assert HomeLive.duration_label(105 * 86_400 + 3 * 3600) == "105 hari 3 jam"
      assert HomeLive.duration_label(-30) == "baru saja"
    end
  end
end
