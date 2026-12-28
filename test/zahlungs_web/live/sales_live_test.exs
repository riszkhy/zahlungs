defmodule ZahlungsWeb.SalesLiveTest do
  @moduledoc """
  Sales history tests: access and render via `get/2`, and the void / return
  flows by driving the LiveView's callbacks (see `ZahlungsWeb.LiveDriver`).
  """
  use ZahlungsWeb.ConnCase, async: true

  import Zahlungs.AccountsFixtures
  import Zahlungs.StoresFixtures
  import Zahlungs.CatalogFixtures
  import Zahlungs.ShiftsFixtures
  import ZahlungsWeb.LiveDriver
  import Ecto.Query, only: [from: 2]

  alias Zahlungs.{Sales, Shifts}
  alias ZahlungsWeb.SalesLive

  defp admin_fixture do
    {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
    admin
  end

  # A cashier on an open shift with one completed sale of 3 units (stock 10 -> 7).
  defp sale_fixture(_context) do
    cashier = user_on_shift_fixture()
    product = product_fixture(price: Decimal.new("1000"), stock: 10)

    {:ok, sale} =
      Sales.create_sale(cashier, [%{product_id: product.id, quantity: 3}], %{amount_paid: "3000"})

    %{cashier: cashier, product: product, sale: sale}
  end

  describe "/sales" do
    test "redirects guests to the log in page", %{conn: conn} do
      conn = get(conn, "/sales")
      assert redirected_to(conn) == "/users/log_in"
    end

    test "lists sales for authenticated users", %{conn: conn} do
      user = user_on_shift_fixture()
      product = product_fixture(price: Decimal.new("1000"), stock: 10)

      {:ok, sale} =
        Sales.create_sale(user, [%{product_id: product.id, quantity: 1}], %{amount_paid: "1000"})

      conn = conn |> log_in_user(user) |> get("/sales")
      response = html_response(conn, 200)
      assert response =~ "Sales"
      assert response =~ sale.code
    end
  end

  describe "date filter" do
    setup :sale_fixture

    test "narrows the list to the chosen shop-local day", %{cashier: cashier, sale: sale} do
      socket = mount_live(SalesLive.Index, cashier)
      today = Date.to_iso8601(Zahlungs.LocalTime.today())

      on_day = event(socket, "filter", %{"date" => today})
      assert sale.id in Enum.map(on_day.assigns.sales, & &1.id)

      assert event(socket, "filter", %{"date" => "2000-01-01"}).assigns.sales == []

      # An unparsable date falls back to "no filter" instead of crashing.
      unfiltered = event(socket, "filter", %{"date" => "not-a-date"})
      assert sale.id in Enum.map(unfiltered.assigns.sales, & &1.id)
    end
  end

  describe "narrow screens" do
    setup :sale_fixture

    test "each sale is also a card that opens its detail", %{cashier: cashier, sale: sale} do
      rendered = SalesLive.Index |> mount_live(cashier) |> html()

      [_, card] = Regex.run(~r{<a[^>]*id="sale-card-#{sale.id}"[^>]*>(.*?)</a>}s, rendered)

      assert rendered =~ ~s(href="/sales/#{sale.id}")
      assert card =~ sale.code
      assert card =~ "completed"
    end
  end

  describe "paging" do
    test "shows 25 per page and clamps out-of-range pages" do
      cashier = user_on_shift_fixture()
      product = product_fixture(price: Decimal.new("1000"), stock: 100)
      day = ~D[2001-06-06]
      {start, _finish} = Zahlungs.LocalTime.day_range(day, day)

      for _ <- 1..26 do
        {:ok, _} =
          Sales.create_sale(cashier, [%{product_id: product.id, quantity: 1}], %{
            amount_paid: "1000"
          })
      end

      Zahlungs.Repo.update_all(
        from(s in Sales.Sale, where: s.user_id == ^cashier.id),
        set: [inserted_at: NaiveDateTime.add(start, 3600)]
      )

      socket =
        SalesLive.Index |> mount_live(cashier) |> event("filter", %{"date" => "2001-06-06"})

      assert socket.assigns.total == 26
      assert socket.assigns.total_pages == 2
      assert length(socket.assigns.sales) == 25
      assert html(socket) =~ "Menampilkan 1–25 dari 26 penjualan"

      # The page buttons push the page as a JSON number.
      last = event(socket, "page", %{"to" => 2})
      assert last.assigns.page == 2
      assert length(last.assigns.sales) == 1
      assert html(last) =~ "Menampilkan 26–26 dari 26 penjualan"

      assert event(last, "page", %{"to" => 99}).assigns.page == 2
      assert event(last, "page", %{"to" => "0"}).assigns.page == 1

      # Changing the filter goes back to the first page.
      assert event(last, "filter", %{"date" => ""}).assigns.page == 1
    end
  end

  describe "void" do
    setup :sale_fixture

    test "a cashier voids their own sale with a reason; stock comes back",
         %{cashier: cashier, product: product, sale: sale} do
      socket =
        SalesLive.Index
        |> mount_live(cashier, action: :show, params: %{"id" => "#{sale.id}"})
        |> event("prompt_void", %{"id" => sale.id})

      assert socket.assigns.voiding.id == sale.id

      socket = event(socket, "do_void", %{"reason" => "salah qty"})

      assert flash(socket, :info) =~ "dibatalkan"
      assert live_redirect(socket) == "/sales"
      assert is_nil(socket.assigns.voiding)

      voided = Sales.get_sale!(store_scope(), sale.id)
      assert voided.status == "void"
      assert voided.void_reason == "salah qty"
      assert voided.voided_by_id == cashier.id
      assert stock_of(product) == 10
    end

    test "a reason is required", %{cashier: cashier, product: product, sale: sale} do
      socket =
        SalesLive.Index
        |> mount_live(cashier)
        |> event("prompt_void", %{"id" => sale.id})
        |> event("do_void", %{"reason" => ""})

      assert flash(socket, :error) =~ "Gagal membatalkan"
      assert Sales.get_sale!(store_scope(), sale.id).status == "completed"
      assert stock_of(product) == 7
    end

    test "a cashier cannot void someone else's sale", %{product: product, sale: sale} do
      socket =
        SalesLive.Index
        |> mount_live(user_fixture())
        |> event("prompt_void", %{"id" => sale.id})
        |> event("do_void", %{"reason" => "iseng"})

      assert flash(socket, :error) =~ "penjualan sendiri"
      assert Sales.get_sale!(store_scope(), sale.id).status == "completed"
      assert stock_of(product) == 7
    end

    test "after the shift is closed only an admin can void",
         %{cashier: cashier, product: product, sale: sale} do
      {:ok, _} = Shifts.close_shift(Shifts.current_shift(cashier), "3000")

      as_cashier =
        SalesLive.Index
        |> mount_live(cashier)
        |> event("prompt_void", %{"id" => sale.id})
        |> event("do_void", %{"reason" => "telat"})

      assert flash(as_cashier, :error) =~ "Shift sudah ditutup"
      assert Sales.get_sale!(store_scope(), sale.id).status == "completed"

      as_admin =
        SalesLive.Index
        |> mount_live(admin_fixture())
        |> event("prompt_void", %{"id" => sale.id})
        |> event("do_void", %{"reason" => "koreksi admin"})

      assert flash(as_admin, :info) =~ "dibatalkan"
      assert Sales.get_sale!(store_scope(), sale.id).status == "void"
      assert stock_of(product) == 10
    end

    test "voiding twice from two open screens restores the stock only once",
         %{cashier: cashier, product: product, sale: sale} do
      prompt = fn ->
        SalesLive.Index |> mount_live(cashier) |> event("prompt_void", %{"id" => sale.id})
      end

      first = prompt.()
      second = prompt.()

      assert flash(event(first, "do_void", %{"reason" => "salah"}), :info) =~ "dibatalkan"
      assert flash(event(second, "do_void", %{"reason" => "salah"}), :error) =~ "tidak bisa"
      assert stock_of(product) == 10
    end

    test "cancelling the prompt leaves the sale alone", %{cashier: cashier, sale: sale} do
      socket =
        SalesLive.Index
        |> mount_live(cashier)
        |> event("prompt_void", %{"id" => sale.id})
        |> event("void_change", %{"reason" => "ragu"})
        |> event("cancel_void")

      assert is_nil(socket.assigns.voiding)
      assert socket.assigns.void_reason == ""
      assert Sales.get_sale!(store_scope(), sale.id).status == "completed"
    end
  end

  describe "how a sale was paid" do
    setup do
      user = user_on_shift_fixture()
      %{user: user, product: product_fixture(price: Decimal.new("25000"), stock: 5)}
    end

    defp paid_with(ctx, method) do
      {:ok, sale} =
        Sales.create_sale(ctx.user, [%{product_id: ctx.product.id, quantity: 1}], %{
          payment_method: method,
          amount_paid: "25000"
        })

      sale
    end

    defp return_popup(sale) do
      SalesLive.Index
      |> mount_live(admin_fixture(), action: :show, params: %{"id" => to_string(sale.id)})
      |> event("prompt_return", %{"id" => sale.id})
      |> html()
    end

    test "the detail says how it was paid", ctx do
      html =
        SalesLive.Index
        |> mount_live(admin_fixture(),
          action: :show,
          params: %{"id" => to_string(paid_with(ctx, "qris").id)}
        )
        |> html()

      assert html =~ ~r{<dt>Cara bayar</dt>\s*<dd>QRIS</dd>}
    end

    test "returning a QRIS sale says to refund through QRIS, not from the drawer", ctx do
      html = return_popup(paid_with(ctx, "qris"))

      assert html =~ "Kembalikan Rp 25.000,00 ke pelanggan lewat QRIS, bukan dari laci."
      refute html =~ "uang tunai dikembalikan dari laci"
    end

    test "returning a cash sale still says the drawer", ctx do
      html = return_popup(paid_with(ctx, "cash"))
      assert html =~ "Kembalikan Rp 25.000,00 tunai dari laci."
    end
  end

  describe "return" do
    setup :sale_fixture

    test "is refused for cashiers", %{cashier: cashier, product: product, sale: sale} do
      socket =
        SalesLive.Index |> mount_live(cashier) |> event("prompt_return", %{"id" => sale.id})

      assert flash(socket, :error) =~ "permission"
      assert is_nil(socket.assigns.returning)

      event(socket, "confirm_return")
      assert Sales.get_sale!(store_scope(), sale.id).status == "completed"
      assert stock_of(product) == 7
    end

    test "a cashier's confirm is refused even with a sale held",
         %{cashier: cashier, product: product, sale: sale} do
      socket = mount_live(SalesLive.Index, cashier)
      held = %{socket | assigns: Map.put(socket.assigns, :returning, sale)}

      refused = event(held, "confirm_return")
      assert flash(refused, :error) =~ "permission"
      assert Sales.get_sale!(store_scope(), sale.id).status == "completed"
      assert stock_of(product) == 7
    end

    test "an admin confirms the return in a popup with Batal first",
         %{product: product, sale: sale} do
      socket =
        SalesLive.Index
        |> mount_live(admin_fixture(), action: :show, params: %{"id" => to_string(sale.id)})
        |> event("prompt_return", %{"id" => sale.id})

      assert socket.assigns.returning.id == sale.id

      rendered = html(socket)
      assert rendered =~ ~s(id="return-modal")
      assert rendered =~ sale.code
      assert rendered =~ ZahlungsWeb.CoreComponents.format_money(sale.total)
      refute rendered =~ "data-confirm"

      {cancel, _} = :binary.match(rendered, ~s(phx-click="cancel_return"))
      {confirm, _} = :binary.match(rendered, ~s(phx-click="confirm_return"))
      assert cancel < confirm

      returned = event(socket, "confirm_return")
      assert flash(returned, :info) =~ "returned; stock restored"
      assert live_redirect(returned) == "/sales"
      assert is_nil(returned.assigns.returning)
      assert Sales.get_sale!(store_scope(), sale.id).status == "returned"
      assert stock_of(product) == 10
    end

    test "cancelling leaves the sale alone", %{sale: sale} do
      socket =
        SalesLive.Index
        |> mount_live(admin_fixture())
        |> event("prompt_return", %{"id" => sale.id})
        |> event("cancel_return")

      assert is_nil(socket.assigns.returning)
      assert Sales.get_sale!(store_scope(), sale.id).status == "completed"
    end

    test "confirm without a popup does nothing", %{product: product, sale: sale} do
      socket = SalesLive.Index |> mount_live(admin_fixture()) |> event("confirm_return")

      assert is_nil(flash(socket, :info))
      assert is_nil(flash(socket, :error))
      assert Sales.get_sale!(store_scope(), sale.id).status == "completed"
      assert stock_of(product) == 7
    end

    test "confirming from two open screens returns once", %{product: product, sale: sale} do
      admin = admin_fixture()

      prompt = fn ->
        SalesLive.Index |> mount_live(admin) |> event("prompt_return", %{"id" => sale.id})
      end

      first = prompt.()
      second = prompt.()

      assert flash(event(first, "confirm_return"), :info) =~ "returned; stock restored"
      assert flash(event(second, "confirm_return"), :error) =~ "already been returned"
      assert stock_of(product) == 10
    end

    test "a return after the shift closed is refunded from the admin's own drawer",
         %{cashier: cashier, sale: sale} do
      {:ok, _} = Shifts.close_shift(Shifts.current_shift(cashier), "103000")
      admin = admin_fixture()
      admin_shift = shift_fixture(admin, "50000")

      SalesLive.Index
      |> mount_live(admin)
      |> event("prompt_return", %{"id" => sale.id})
      |> event("confirm_return")

      assert [%{category: "refund"}] = Shifts.list_cash_movements(admin_shift)
      assert Decimal.equal?(Shifts.expected_cash(admin_shift), Decimal.new("47000"))
    end

    test "the detail popup's Return button opens the popup", %{sale: sale} do
      rendered =
        SalesLive.Index
        |> mount_live(admin_fixture(), action: :show, params: %{"id" => to_string(sale.id)})
        |> html()

      assert rendered =~ "prompt_return"
      refute rendered =~ "data-confirm"
    end
  end

  describe "MD3" do
    setup :sale_fixture

    test "the page is MD3 with no old classes", %{cashier: cashier} do
      rendered = SalesLive.Index |> mount_live(cashier) |> html()

      assert rendered =~ ~s(class="md3 )
      assert rendered =~ ~s(id="sales")
      assert rendered =~ "rounded-md3-lg"

      # The shared pagination keeps its own look.
      [page | _] = String.split(rendered, ~r/<p[^>]*>Menampilkan/)

      for old <- ~w(list-card form-control btn-sm btn-link gray- green- red- amber-) do
        refute page =~ old, "found #{old}"
      end
    end

    test "rows and cards carry a badge per status", %{
      cashier: cashier,
      product: product,
      sale: sale
    } do
      {:ok, voided} =
        Sales.create_sale(cashier, [%{product_id: product.id, quantity: 1}], %{
          amount_paid: "1000"
        })

      {:ok, _} = Sales.void_sale(voided, cashier, "salah")

      {:ok, returned} =
        Sales.create_sale(cashier, [%{product_id: product.id, quantity: 1}], %{
          amount_paid: "1000"
        })

      {:ok, _} = Sales.return_sale(returned, admin_fixture())

      rendered = SalesLive.Index |> mount_live(cashier) |> html()

      for {id, tone} <- [
            {sale.id, "bg-primary-container"},
            {voided.id, "bg-surface-container-highest"},
            {returned.id, "bg-error-container"}
          ] do
        [row] = Regex.run(~r{<tr[^>]*id="sales-#{id}".*?</tr>}s, rendered)
        assert row =~ tone
        [card] = Regex.run(~r{<a[^>]*id="sale-card-#{id}".*?</a>}s, rendered)
        assert card =~ tone
      end
    end

    test "the Store column shows only for all stores", %{cashier: cashier, sale: sale} do
      refute SalesLive.Index |> mount_live(cashier) |> html() =~ ">Store<"

      rendered = SalesLive.Index |> mount_live(admin_fixture(), store: "all") |> html()
      assert rendered =~ ">Store<"
      [row] = Regex.run(~r{<tr[^>]*id="sales-#{sale.id}".*?</tr>}s, rendered)
      assert row =~ default_store().name
    end

    test "the detail popup is MD3", %{sale: sale} do
      rendered =
        SalesLive.Index
        |> mount_live(admin_fixture(), action: :show, params: %{"id" => to_string(sale.id)})
        |> html()

      assert rendered =~ ~s(id="sale-modal")
      assert rendered =~ "rounded-md3-xl"
      [tag] = Regex.run(~r{<a[^>]*href="/sales/#{sale.id}/receipt"[^>]*>}, rendered)
      assert tag =~ ~s(target="_blank")
      assert rendered =~ "Batalkan (koreksi)"
      assert rendered =~ "Return / Refund"
      refute rendered =~ "data-confirm"
    end

    test "the void popup puts the reason first", %{cashier: cashier, sale: sale} do
      rendered =
        SalesLive.Index
        |> mount_live(cashier)
        |> event("prompt_void", %{"id" => sale.id})
        |> html()

      [_, popup] = String.split(rendered, ~s(id="void-modal"), parts: 2)
      {reason, _} = :binary.match(popup, ~s(name="reason"))
      {cancel, _} = :binary.match(popup, ~s(phx-click="cancel_void"))
      assert reason < cancel
      assert popup =~ "rounded-md3-xl"
    end
  end

  test "a sale's detail shows its minimum spend under the subtotal" do
    Zahlungs.PromotionsFixtures.spend_fixture("100000", "10000", %{name: "Belanja Hemat"})
    cashier = user_on_shift_fixture()

    [coffee, bread] =
      for price <- ["20000", "14000"], do: product_fixture(price: Decimal.new(price))

    cart = [%{product_id: coffee.id, quantity: 4}, %{product_id: bread.id, quantity: 2}]
    {:ok, sale} = Sales.create_sale(cashier, cart, %{amount_paid: "98000"})

    detail =
      SalesLive.Index
      |> mount_live(cashier, action: :show, params: %{"id" => to_string(sale.id)})
      |> html()
      |> String.split(~s(id="sale-modal"), parts: 2)
      |> List.last()

    assert detail =~ "Rp 80.000,00"
    assert detail =~ "Rp 28.000,00"
    assert detail =~ ~r{Subtotal</dt><dd>Rp 108\.000,00}
    assert detail =~ ~r{Belanja Hemat</dt>\s*<dd[^>]*>−Rp 10\.000,00}
    assert detail =~ ~r{Total</dt><dd>Rp 98\.000,00}
  end

  test "a transfer sale's detail names the account" do
    cashier = user_on_shift_fixture()
    product = product_fixture(price: Decimal.new("5000"), stock: 10)
    account = transfer_account_fixture(%{account_number: "1234567890"})

    {:ok, sale} =
      Sales.create_sale(cashier, [%{product_id: product.id, quantity: 1}], %{
        payment_method: "transfer",
        transfer_account_id: account.id
      })

    rendered =
      SalesLive.Index
      |> mount_live(cashier, action: :show, params: %{"id" => "#{sale.id}"})
      |> html()

    assert rendered =~ ~r/<dt>Ke<\/dt>\s*<dd[^>]*>Bank Contoh 1234567890 a\.n\. Toko Contoh<\/dd>/
  end
end
