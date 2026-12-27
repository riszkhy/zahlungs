defmodule ZahlungsWeb.PlatformLive.CentralServicesTest do
  # Not async: the products are the whole platform's.
  use ZahlungsWeb.ConnCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.CentralServicesFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Accounts, CentralServices}
  alias Zahlungs.Services.Provider.Sbi.StubClient
  alias ZahlungsWeb.PlatformLive.CentralServices, as: Page

  @form %{
    "name" => "Pulsa Contoh 10.000",
    "category" => "pulsa",
    "operator" => "",
    "provider_code" => "T10",
    "cost" => "10.150",
    "margin_type" => "amount",
    "margin_value" => "250",
    "price_rounding" => "0",
    "active" => "true"
  }

  setup do
    clear_central_services()
    %{operator: superadmin_fixture()}
  end

  defp form(changes \\ %{}), do: %{"product" => Map.merge(@form, changes)}

  defp products(operator) do
    {:ok, products} = CentralServices.list_products(operator)
    products
  end

  test "is for the platform operator only", %{conn: conn, operator: operator} do
    cashier = user_fixture()
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    product = central_product_fixture(operator)

    for path <- [
          "/platform/services",
          "/platform/services/new",
          "/platform/services/#{product.id}/edit"
        ] do
      assert conn |> get(path) |> redirected_to() == "/users/log_in"

      for user <- [cashier, admin],
          do: assert(build_conn() |> log_in_user(user) |> get(path) |> redirected_to() == "/")

      page = build_conn() |> log_in_user(operator) |> get(path) |> html_response(200)
      assert page =~ "Layanan pusat"
      assert page =~ "Dijual oleh usaha yang memakai layanan pusat"
    end
  end

  test "lists each product's cost, harga usaha and margin", %{operator: operator} do
    central_product_fixture(operator, %{"name" => "Pulsa Contoh"})
    central_bill_fixture(operator, %{"active" => "false"})
    socket = mount_live(Page, operator)
    page = html(socket)

    assert page =~ "Modal Rp 10.150"
    assert page =~ "Rp 10.400"
    assert page =~ "Untung Rp 250"
    assert page =~ "Admin SBI Rp 2.500/bulan"
    assert page =~ "Biaya pengelola Rp 500/bulan"
    assert page =~ "Nonaktif"

    page = socket |> event("filter", %{"category" => "tagihan", "search" => ""}) |> html()
    assert page =~ "Tagihan Contoh"
    refute page =~ "Pulsa Contoh"

    page = socket |> event("filter", %{"category" => "", "search" => "xyz"}) |> html()
    assert page =~ "Tidak ada produk yang cocok"
  end

  test "shows 25 a page", %{operator: operator} do
    for n <- 10..35, do: central_product_fixture(operator, %{"name" => "Produk #{n}"})
    socket = mount_live(Page, operator)
    assert html(socket) =~ "Produk 34"
    refute html(socket) =~ "Produk 35"

    socket = event(socket, "page", %{"to" => 2})
    assert html(socket) =~ "Produk 35"

    # Its only product goes: back to the page that still exists.
    last = Enum.find(products(operator), &(&1.name == "Produk 35"))
    assert socket |> event("delete", %{"id" => last.id}) |> html() =~ "Produk 34"
  end

  test "a product is added, its price shown while typing", %{operator: operator} do
    socket = mount_live(Page, operator, action: :new)
    page = socket |> event("change", form(%{"price_rounding" => "500"})) |> html()
    assert page =~ "Rp 10.500"

    socket = event(socket, "save", form())
    assert flash(socket, :info) == "Pulsa Contoh 10.000 disimpan."

    assert [%{name: "Pulsa Contoh 10.000", provider_code: "T10", active: true}] =
             products(operator)

    # The same code again.
    page =
      Page |> mount_live(operator, action: :new) |> event("save", form()) |> html()

    assert page =~ "sudah ada di daftar"
    assert [_one] = products(operator)
  end

  test "an amount that can't be read is refused and stays as typed", %{operator: operator} do
    socket = mount_live(Page, operator, action: :new)

    for {field, typed} <- [{"cost", "1500000.00"}, {"margin_value", "1,500,000"}] do
      page = socket |> event("save", form(%{field => typed})) |> html()
      assert page =~ "tulis seperti 1.500.000"
      assert page =~ ~s(value="#{typed}")
    end

    assert products(operator) == []
  end

  test "a percent margin, and a bill's fee", %{operator: operator} do
    socket = mount_live(Page, operator, action: :new)
    # The number typed so far meant something else: "1.500" isn't 1,5%.
    socket = event(socket, "change", form(%{"margin_value" => "1.500"}))
    switched = form(%{"margin_type" => "percent", "margin_value" => "1.500"})
    socket = event(socket, "change", switched)
    refute html(socket) =~ ~s(value="1.500")
    refute html(socket) =~ "Harga usaha:"

    percent = form(%{"margin_type" => "percent", "margin_value" => "2,5"})
    socket = event(socket, "change", percent)
    assert html(socket) =~ "Rp 10.404"

    bill = form(%{"category" => "tagihan", "cost" => "2.500", "margin_value" => "500"})
    socket = event(socket, "change", bill)
    refute html(socket) =~ "Rp 100.500"
    page = socket |> event("change", bill) |> html()
    assert page =~ "Biaya pengelola per bulan"
    assert page =~ "Rp 100.500"
    refute page =~ "Jenis untung"
  end

  test "a product is changed", %{operator: operator} do
    product =
      central_product_fixture(operator, %{"margin_type" => "percent", "margin_value" => "2.5"})

    socket =
      mount_live(Page, operator, action: :edit, params: %{"id" => to_string(product.id)})

    assert html(socket) =~ ~s(value="10.150")
    assert html(socket) =~ ~s(value="2,5")
    event(socket, "save", form(%{"cost" => "10.200"}))
    assert [%{id: id, cost: cost}] = products(operator)
    assert id == product.id
    assert Decimal.equal?(cost, 10_200)
  end

  test "editing a product that is gone goes back to the list", %{operator: operator} do
    socket = mount_live(Page, operator, action: :edit, params: %{"id" => "0"})
    assert flash(socket, :error) == "Produk tidak ditemukan."
  end

  test "deleting asks first", %{operator: operator} do
    product = central_product_fixture(operator)
    socket = mount_live(Page, operator)
    assert html(socket) =~ "Hapus #{product.name}?"
    socket = event(socket, "delete", %{"id" => product.id})
    assert flash(socket, :info) == "#{product.name} dihapus."
    assert products(operator) == []

    assert flash(event(socket, "delete", %{"id" => product.id}), :error) ==
             "Produk tidak ditemukan."
  end

  test "SBI's list fills the form", %{operator: operator} do
    socket = mount_live(Page, operator, action: :new)
    # Nothing asked for: SBI isn't either.
    socket = event(socket, "search_catalog", %{"q" => " "})
    assert StubClient.requests() == []

    StubClient.expect("pricelist", {:ok, 200, pricelist()})
    socket = event(socket, "search_catalog", %{"q" => "three"})
    assert html(socket) =~ "THREE 10.000"

    socket = event(socket, "pick_catalog", %{"code" => "T10"})
    page = html(socket)
    assert page =~ ~r/<option selected[^>]*value="tri"/
    assert page =~ ~s(value="THREE 10.000")
    assert page =~ ~s(value="T10")
    assert page =~ ~s(value="10.150")

    # Nothing of the item picked before stays.
    bare = %{
      "Pulsa Reguler" => [%{"code" => "X1", "name" => "PULSA LAIN", "gangguan" => "Tidak"}]
    }

    StubClient.expect("pricelist", {:ok, 200, bare})
    other = socket |> event("search_catalog", %{"q" => "lain"})
    page = other |> event("pick_catalog", %{"code" => "X1"}) |> html()
    assert page =~ ~s(value="X1")
    refute page =~ ~s(value="10.150")
    refute page =~ ~r/<option selected[^>]*value="tri"/

    # A bill's cost is SBI's admin fee per month.
    StubClient.expect("pricelist", {:ok, 200, pricelist()})
    socket = event(socket, "search_catalog", %{"q" => "plnx"})
    page = socket |> event("pick_catalog", %{"code" => "PLNX"}) |> html()
    assert page =~ "Biaya pengelola per bulan"
    assert page =~ ~s(value="2.500")

    StubClient.expect("pricelist", {:error, :timeout})
    socket = event(socket, "search_catalog", %{"q" => "three"})
    assert html(socket) =~ "Daftar harga SBI tidak bisa diambil."
  end

  test "the form says a change is for every organization", %{operator: operator} do
    page = Page |> mount_live(operator, action: :new) |> html()

    assert page =~
             "Berlaku langsung di semua usaha. Kalau tidak aktif, produk ini berhenti dijual."
  end

  test "prices from SBI are seen before they are saved", %{operator: operator} do
    ask = &(&1 |> event("price_update") |> async(:price_update))
    socket = ask.(mount_live(Page, operator, connected: true))
    assert flash(socket, :error) == "Isi akun SBI dulu."

    central_account_fixture(operator)
    central_product_fixture(operator, %{"name" => "Pulsa A", "provider_code" => "A"})
    central_product_fixture(operator, %{"name" => "Pulsa B", "provider_code" => "B"})
    central_product_fixture(operator, %{"name" => "Pulsa C", "provider_code" => "C"})
    socket = mount_live(Page, operator, connected: true)

    # SBI may take minutes: the page waits without blocking, and asks once.
    sbi_prices(%{"A" => 10_300, "B" => {10_150, "kosong"}})
    waiting = event(socket, "price_update")
    assert html(waiting) =~ "Mengambil harga dari SBI"
    shown = waiting |> event("price_update") |> async(:price_update)
    refute_receive {:phoenix, :async_result, _second}, 200
    refute html(shown) =~ "Mengambil harga dari SBI"
    page = html(shown)
    assert page =~ "Perubahan dari SBI (2 produk)"
    assert page =~ "Modal Rp 10.150 → Rp 10.300"
    assert page =~ "Harga usaha Rp 10.400 → Rp 10.550"
    assert page =~ "Kosong di SBI"
    assert page =~ "SBI tidak menjawab untuk 1 produk"
    assert page =~ "Modal baru juga mengubah harga jual usaha yang memakai akunnya sendiri."

    refute shown |> event("cancel_price_update") |> html() =~ "Perubahan dari SBI"
    assert [cost | _] = operator |> products() |> Enum.map(& &1.cost)
    assert Decimal.equal?(cost, 10_150)

    saved = event(shown, "apply_price_update")
    assert flash(saved, :info) == "2 produk diperbarui."
    refute html(saved) =~ "Perubahan dari SBI"
    assert html(saved) =~ "Modal Rp 10.300"
    # A second click has nothing left to save.
    assert saved |> event("apply_price_update") |> flash(:info) == nil

    sbi_prices(%{"A" => 10_300, "B" => {10_150, "kosong"}, "C" => 10_150})
    assert saved |> ask.() |> flash(:info) == "Tidak ada perubahan harga."

    sbi_prices(%{})

    assert saved |> ask.() |> flash(:error) ==
             "Harga SBI tidak bisa diambil. Coba lagi."

    {:noreply, crashed} = Page.handle_async(:price_update, {:exit, :boom}, waiting)
    assert flash(crashed, :error) == "Harga SBI tidak bisa diambil. Coba lagi."
    refute html(crashed) =~ "Mengambil harga dari SBI"
  end

  describe "the default margin" do
    setup %{operator: operator} do
      central_account_fixture(operator)
      :ok
    end

    defp line(socket) do
      [_, line] = Regex.run(~r/<p id="default-margin"[^>]*>(.*?)<\/p>/s, html(socket))
      line |> String.replace(~r/<[^>]*>/, " ") |> String.replace(~r/\s+/, " ") |> String.trim()
    end

    defp review(socket, amount) do
      socket
      |> event("open_default")
      |> event("review_default", %{"default" => %{"amount" => amount}})
    end

    test "is seen, reviewed, then saved", %{operator: operator} do
      socket = mount_live(Page, operator, action: :index)
      assert line(socket) =~ "Untung bawaan usaha: belum diisi"

      popup = review(socket, "1.000")
      assert html(popup) =~ "Dari belum diisi menjadi Rp 1.000."
      assert html(popup) =~ "Berlaku untuk 0 usaha di layanan pusat"
      assert CentralServices.default_margin() == nil

      saved = event(popup, "save_default")
      assert flash(saved, :info) == "Untung bawaan usaha disimpan."
      assert line(saved) =~ "Untung bawaan usaha: Rp 1.000"
      assert saved.assigns.default_popup == nil

      {:ok, _} =
        CentralServices.set_source(operator, Zahlungs.StoresFixtures.default_org().id, "central")

      popup = review(saved, "2.000")
      assert html(popup) =~ "Dari Rp 1.000 menjadi Rp 2.000."
      assert html(popup) =~ "Berlaku untuk 1 usaha"
      closed = event(popup, "cancel_default")
      assert event(closed, "save_default").assigns.default_popup == nil
      assert Decimal.equal?(CentralServices.default_margin(), 1000)
    end

    test "saves only what was reviewed", %{operator: operator} do
      socket = mount_live(Page, operator, action: :index)
      event(socket, "save_default")
      socket |> event("open_default") |> event("save_default")
      assert CentralServices.default_margin() == nil
    end

    test "says what 0 and empty mean", %{operator: operator} do
      {:ok, _} = CentralServices.set_default_margin(operator, "1000")
      socket = mount_live(Page, operator, action: :index)

      zero = review(socket, "0")
      assert html(zero) =~ "Dijual persis seharga harga usaha: untung usaha Rp 0."
      socket = event(zero, "save_default")
      assert line(socket) =~ "Untung bawaan usaha: Rp 0"

      blank = review(socket, "")
      assert html(blank) =~ "Dari Rp 0 menjadi belum diisi."
      assert html(blank) =~ "Produk yang belum diatur berhenti dijual di 0 usaha."
      assert blank |> event("save_default") |> line() =~ "belum diisi"
      assert CentralServices.default_margin() == nil
    end

    test "a wrong amount stays as typed", %{operator: operator} do
      socket = mount_live(Page, operator, action: :index)

      for wrong <- ["1500000.00", "100.001", "10,50", "abc", "-5"] do
        popup = review(socket, wrong)
        assert popup.assigns.default_popup.step == :form
        assert html(popup) =~ ~s(value="#{wrong}")
        assert popup.assigns.default_popup.error
      end

      assert CentralServices.default_margin() == nil
    end
  end

  test "without an account there is no default margin to set", %{operator: operator} do
    socket = mount_live(Page, operator, action: :index)
    refute html(socket) =~ "Untung bawaan usaha"
    socket = socket |> event("open_default") |> event("save_default")
    assert socket.assigns.default_popup == nil
  end
end
