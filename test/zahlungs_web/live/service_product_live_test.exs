defmodule ZahlungsWeb.ServiceProductLiveTest do
  # Not async: the operator's products and account are the whole platform's.
  use ZahlungsWeb.ConnCase, async: false

  import Ecto.Query, only: [where: 2]

  import Zahlungs.AccountsFixtures
  import Zahlungs.CentralServicesFixtures
  import Zahlungs.ServicesFixtures
  import Zahlungs.StoresFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Accounts, CentralServices, Repo, Services}
  alias ZahlungsWeb.PlatformLive
  alias ZahlungsWeb.ServiceProductLive.Index

  setup do
    clear_central_services()
    org = default_org()
    operator = superadmin_fixture()
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    central_account_fixture(operator)
    {:ok, _} = CentralServices.set_source(operator, org.id, "central")
    pulsa = central_product_fixture(operator, %{"name" => "Pulsa Contoh"})
    bill = central_bill_fixture(operator)
    %{operator: operator, admin: admin, org: org, pulsa: pulsa, bill: bill}
  end

  defp text(socket) do
    socket |> html() |> String.replace(~r/<[^>]*>/, " ") |> String.replace(~r/\s+/, " ")
  end

  defp save(socket, attrs),
    do: event(socket, "save", %{"margin" => attrs})

  defp margins(attrs \\ %{}) do
    base = %{"margin_type" => "amount", "margin_value" => "1600", "price_rounding" => "0"}
    Enum.into(attrs, Map.put(base, "bill_fee", "3000"))
  end

  test "is an admin's page, at one address", %{conn: conn} = ctx do
    admin = log_in_user(conn, ctx.admin)
    assert html_response(get(admin, "/admin/services"), 200) =~ "Pulsa Contoh"
    assert redirected_to(get(admin, "/admin/services/central")) == "/admin/services"
    assert response(get(admin, "/admin/services/new"), 404)
    assert response(get(admin, "/admin/services/#{ctx.pulsa.id}/edit"), 404)

    cashier = log_in_user(conn, user_fixture())
    assert redirected_to(get(cashier, "/admin/services")) == "/"
    assert redirected_to(get(cashier, "/admin/services/central")) == "/"
  end

  describe "on own deposit accounts" do
    setup ctx do
      {:ok, _} = CentralServices.set_source(ctx.operator, ctx.org.id, "own")
      %{account: api_account_fixture()}
    end

    test "it lists the operator's cost, never harga usaha", ctx do
      {:ok, 1} = Services.CentralCatalog.set_margins(ctx.admin, [ctx.pulsa.id], margins())
      socket = mount_live(Index, ctx.admin)
      page = text(socket)
      assert page =~ "Modal Rp 10.150"
      assert page =~ "Harga jual Rp 11.750"
      assert page =~ "Modal mengikuti tagihan"
      assert page =~ "Belum diatur"

      popup = event(socket, "open", %{"id" => ctx.pulsa.id})
      assert text(popup) =~ "Persen dari modal"
      assert text(popup) =~ "Harga jual Rp 11.750"

      for shown <- [page, text(popup)],
          hidden <- ["Harga usaha", "harga usaha", "10.400", " 250"] do
        refute shown =~ hidden
      end

      for gone <- ["Produk baru", "Cari di daftar SBI", "Perbarui dari SBI", "/edit"] do
        refute html(socket) =~ gone
      end
    end

    test "a product is on the cashier's list once its margin is set", ctx do
      assign_account(default_store(), ctx.account)
      Zahlungs.ShiftsFixtures.shift_fixture(ctx.admin, "0")
      cashier = mount_live(ZahlungsWeb.ServiceLive.Index, ctx.admin)
      refute html(cashier) =~ "Pulsa Contoh"

      assert text(cashier) =~
               "Belum ada produk Pulsa. Admin mengatur untungnya di menu Produk layanan."

      Index
      |> mount_live(ctx.admin)
      |> event("open", %{"id" => ctx.pulsa.id})
      |> save(%{"margin_type" => "amount", "margin_value" => "1.600"})

      assert ZahlungsWeb.ServiceLive.Index |> mount_live(ctx.admin) |> html() =~ "Pulsa Contoh"
    end

    test "a product SBI charges more for than the operator's cost says so", ctx do
      {:ok, 1} = Services.CentralCatalog.set_margins(ctx.admin, [ctx.pulsa.id], margins())
      refute Index |> mount_live(ctx.admin) |> text() =~ "Modal SBI naik"

      later = NaiveDateTime.utc_now() |> NaiveDateTime.add(60) |> NaiveDateTime.truncate(:second)

      Repo.update_all(where(Services.Product, central_product_id: ^ctx.pulsa.id),
        set: [provider_price: Decimal.new("10500"), provider_checked_at: later]
      )

      assert Index |> mount_live(ctx.admin) |> text() =~ "Modal SBI naik"
      {:ok, _} = CentralServices.set_source(ctx.operator, ctx.org.id, "central")
      refute Index |> mount_live(ctx.admin) |> text() =~ "Modal SBI naik"
    end

    test "typed products without a twin are only taken off sale, put back or deleted", ctx do
      refute Index |> mount_live(ctx.admin) |> text() =~ "Belum ada di daftar pusat"

      typed = service_product_fixture(%{name: "Pulsa Lama", provider_code: "OLD"})
      service_product_fixture(%{name: "Token Lama", category: "token_pln"})
      socket = mount_live(Index, ctx.admin)
      page = text(socket)
      assert page =~ "Belum ada di daftar pusat"

      assert page =~
               "Tetap dijual dengan harga terakhirnya. Minta pengelola Zahlungs menambahkan kodenya " <>
                 "supaya untungnya bisa diatur lagi."

      assert page =~ "Harga jual Rp 12.000"
      assert html(socket) =~ "Hapus produk layanan ini? Transaksi lamanya tetap tersimpan."
      refute page =~ "Ubah untung"

      assert text(event(socket, "filter", %{"search" => "old", "category" => ""})) =~ "Pulsa Lama"
      only_tokens = event(socket, "filter", %{"search" => "", "category" => "token_pln"})
      refute text(only_tokens) =~ "Pulsa Lama"
      assert text(only_tokens) =~ "Token Lama"

      off = event(socket, "sell_unlinked", %{"id" => "#{typed.id}", "on" => "false"})
      assert text(off) =~ "Tidak dijual"
      refute "Pulsa Lama" in Enum.map(Services.list_products(active: true), & &1.name)
      on = event(off, "sell_unlinked", %{"id" => "#{typed.id}", "on" => "true"})
      assert "Pulsa Lama" in Enum.map(Services.list_products(active: true), & &1.name)

      gone = event(on, "delete_unlinked", %{"id" => "#{typed.id}"})
      refute text(gone) =~ "Pulsa Lama"
      # Deleted by another tab meanwhile.
      late = event(on, "delete_unlinked", %{"id" => "#{typed.id}"})
      assert flash(late, :error) == "Produknya sudah berubah. Periksa daftarnya lagi."
    end

    test "a bill's other fee by hand is told where bills are entered by hand", ctx do
      {:ok, 1} = Services.CentralCatalog.set_margins(ctx.admin, [ctx.bill.id], margins())
      link = where(Services.Product, central_product_id: ^ctx.bill.id)
      Repo.update_all(link, set: [margin_value: Decimal.new("2500")])

      page = Index |> mount_live(ctx.admin) |> text()
      assert page =~ "Total SBI + Rp 3.000 per bulan"
      refute page =~ "Dicatat manual"

      change_deposit_account(ctx.account, %{mode: "manual"})
      assert Index |> mount_live(ctx.admin) |> text() =~ "Dicatat manual: + Rp 2.500 per bulan"
      Repo.update_all(link, set: [margin_type: "percent", margin_value: Decimal.new("2")])
      assert Index |> mount_live(ctx.admin) |> text() =~ "Dicatat manual: + 2% dari tagihan"

      # Set here, both are the same.
      {:ok, 1} = Services.CentralCatalog.set_margins(ctx.admin, [ctx.bill.id], margins())
      refute Index |> mount_live(ctx.admin) |> text() =~ "Dicatat manual"
    end
  end

  test "changing only the rounding never loses another fee by hand", ctx do
    {:ok, _} = CentralServices.set_source(ctx.operator, ctx.org.id, "own")
    deposit_account_fixture()
    {:ok, 1} = Services.CentralCatalog.set_margins(ctx.admin, [ctx.bill.id], margins())
    link = where(Services.Product, central_product_id: ^ctx.bill.id)
    Repo.update_all(link, set: [margin_value: Decimal.new("2500"), api_extra_fee: Decimal.new(0)])

    popup = Index |> mount_live(ctx.admin) |> event("open", %{"id" => ctx.bill.id})

    assert text(popup) =~
             "Sekarang Rp 0 per bulan lewat API dan Rp 2.500 per bulan yang dicatat manual. " <>
               "Yang Anda isi berlaku untuk keduanya."

    refused = save(popup, %{"price_rounding" => "500"})
    assert text(refused) =~ "wajib diisi"
    assert Decimal.equal?(Repo.one!(link).margin_value, 2500)

    saved = save(refused, %{"bill_fee" => "2.500", "price_rounding" => "500"})
    assert flash(saved, :info) == "Untung Tagihan Contoh disimpan."
    assert %{margin_value: by_hand, api_extra_fee: on_api} = Repo.one!(link)
    assert {Decimal.equal?(by_hand, 2500), Decimal.equal?(on_api, 2500)} == {true, true}
    refute saved |> event("open", %{"id" => ctx.bill.id}) |> text() =~ "Yang Anda isi berlaku"
  end

  test "without an active deposit account the operator's cost isn't told", %{conn: conn} = ctx do
    {:ok, 1} = Services.CentralCatalog.set_margins(ctx.admin, [ctx.pulsa.id], margins())
    {:ok, _} = CentralServices.set_source(ctx.operator, ctx.org.id, "own")
    service_product_fixture(%{name: "Pulsa Lama"})

    page = Index |> mount_live(ctx.admin) |> text()

    assert page =~
             "Layanan belum diaktifkan untuk usaha Anda. Hubungi pengelola Zahlungs."

    assert page =~ "Pulsa Lama"
    refute page =~ "Pulsa Contoh"
    refute page =~ "Pengelola belum menyediakan"

    conn = conn |> log_in_user(ctx.admin) |> get("/admin/services/export.xlsx")
    {:ok, files} = :zip.unzip(response(conn, 200), [:memory])
    xml = Map.new(files, fn {n, c} -> {to_string(n), c} end)["xl/worksheets/sheet1.xml"]
    assert xml =~ "Pulsa Lama"
    refute xml =~ "Pulsa Contoh"
  end

  test "without a deposit account only what is of use is shown", ctx do
    {:ok, _} = CentralServices.set_source(ctx.operator, ctx.org.id, "own")
    tools = ["Atur untung Anda", "Cari nama atau kode", "Semua kategori", "Export Excel"]

    empty = Index |> mount_live(ctx.admin) |> html()
    assert empty =~ "Layanan belum diaktifkan untuk usaha Anda. Hubungi pengelola Zahlungs."
    refute empty =~ "akun deposit"
    assert empty =~ "Saldo layanan"
    for tool <- tools, do: refute(empty =~ tool)

    # Products typed before: looked through and exported, but not on sale.
    service_product_fixture(%{name: "Pulsa Lama"})
    page = mount_live(Index, ctx.admin)
    refute html(page) =~ "Atur untung Anda"
    refute html(page) =~ "Tetap dijual"
    for tool <- tl(tools), do: assert(html(page) =~ tool)

    # The search stays while it finds nothing.
    searched = event(page, "filter", %{"search" => "tidak ada", "category" => ""})
    assert html(searched) =~ "Tidak ada produk yang cocok."
    for tool <- tl(tools), do: assert(html(searched) =~ tool)

    deposit_account_fixture()
    with_account = Index |> mount_live(ctx.admin) |> html()
    assert with_account =~ "Tetap dijual"
    for tool <- tools, do: assert(with_account =~ tool)
  end

  test "an organization whose own account is off is told about the account", ctx do
    {:ok, _} = CentralServices.set_source(ctx.operator, ctx.org.id, "own")
    change_deposit_account(deposit_account_fixture(), %{active: false})

    page = Index |> mount_live(ctx.admin) |> text()
    assert page =~ "Belum ada akun deposit yang aktif, jadi layanan belum bisa dijual."
    refute page =~ "Layanan belum diaktifkan"
  end

  test "a search that finds only typed products doesn't say nothing matches", ctx do
    {:ok, _} = CentralServices.set_source(ctx.operator, ctx.org.id, "own")
    deposit_account_fixture()
    service_product_fixture(%{name: "Pulsa Lama"})
    page = mount_live(Index, ctx.admin)

    found = page |> event("filter", %{"search" => "lama", "category" => ""}) |> text()
    assert found =~ "Pulsa Lama"
    refute found =~ "Tidak ada produk yang cocok"

    none = page |> event("filter", %{"search" => "tidak ada", "category" => ""}) |> text()
    assert none =~ "Tidak ada produk yang cocok"
  end

  test "a product turned off by the operator meanwhile isn't saved", ctx do
    popup = Index |> mount_live(ctx.admin) |> event("open", %{"id" => ctx.pulsa.id})
    {:ok, _} = CentralServices.update_product(ctx.operator, ctx.pulsa, %{"active" => "false"})
    socket = save(popup, %{"margin_type" => "amount", "margin_value" => "1.600"})
    assert flash(socket, :error) == "Produknya sudah berubah. Periksa daftarnya lagi."
    refute text(socket) =~ "Pulsa Contoh"
    assert Services.list_products() == []
  end

  test "on central it lists harga usaha, and what isn't set", ctx do
    page = Index |> mount_live(ctx.admin) |> text()
    assert page =~ "Pulsa Contoh"
    assert page =~ "Harga usaha Rp 10.400"
    assert page =~ "Harga usaha mengikuti tagihan"
    assert page =~ "Belum diatur"
    refute page =~ "10.150"
    refute page =~ "Produk baru"
    refute page =~ "Perbarui dari SBI"
    refute page =~ "Modal"
  end

  test "one product's margin is set and changed", ctx do
    popup = Index |> mount_live(ctx.admin) |> event("open", %{"id" => ctx.pulsa.id})
    assert text(popup) =~ "Atur untung Pulsa Contoh"
    refute html(popup) =~ "margin[bill_fee]"

    socket = save(popup, %{"margin_type" => "amount", "margin_value" => "1.600"})
    assert flash(socket, :info) == "Untung Pulsa Contoh disimpan."
    page = text(socket)
    assert page =~ "Untung Rp 1.600"
    assert page =~ "Harga jual Rp 12.000"
    refute page =~ "Atur untung Pulsa Contoh"

    again = event(socket, "open", %{"id" => ctx.pulsa.id})
    assert html(again) =~ ~s(value="1.600")
  end

  test "several at once: each kind of product its own amount", ctx do
    socket = mount_live(Index, ctx.admin)
    ids = [to_string(ctx.pulsa.id), to_string(ctx.bill.id)]

    popup = socket |> event("tick", %{"ids" => ids}) |> event("open_ticked")
    assert text(popup) =~ "Atur untung 2 produk"

    socket =
      save(popup, %{"margin_type" => "amount", "margin_value" => "1.600", "bill_fee" => "1.500"})

    assert flash(socket, :info) == "Untung 2 produk disimpan."
    assert text(socket) =~ "Harga usaha + Rp 1.500 per bulan"
    assert length(Services.list_products()) == 2
  end

  test "a wrong or blank amount stays in the popup as typed, saving nothing", ctx do
    popup = Index |> mount_live(ctx.admin) |> event("open", %{"id" => ctx.pulsa.id})

    for {typed, error} <- [
          {"", "wajib diisi"},
          {"1500.00", "tulis seperti 1.500.000"},
          {"-5", "isi tanpa tanda minus"}
        ] do
      socket = save(popup, %{"margin_type" => "amount", "margin_value" => typed})
      assert text(socket) =~ error
      assert html(socket) =~ ~s(value="#{typed}") or typed == ""
    end

    assert Services.list_products() == []
  end

  test "changing the kind of margin clears the amount", ctx do
    popup =
      Index
      |> mount_live(ctx.admin)
      |> event("open", %{"id" => ctx.pulsa.id})
      |> event("change", %{"margin" => %{"margin_type" => "amount", "margin_value" => "1.600"}})

    assert text(popup) =~ "Harga jual Rp 12.000"

    popup =
      event(popup, "change", %{
        "margin" => %{"margin_type" => "percent", "margin_value" => "1.600"}
      })

    refute html(popup) =~ "1.600"
  end

  test "a product is taken off sale and put back", ctx do
    socket =
      Index
      |> mount_live(ctx.admin)
      |> event("open", %{"id" => ctx.pulsa.id})
      |> save(%{"margin_type" => "amount", "margin_value" => "1.600"})
      |> event("sell", %{"id" => ctx.pulsa.id, "on" => "false"})

    assert text(socket) =~ "Tidak dijual"
    assert Services.list_products(active: true) == []

    event(socket, "sell", %{"id" => ctx.pulsa.id, "on" => "true"})
    assert [_] = Services.list_products(active: true)
  end

  test "narrowing the list unticks what is no longer on it", ctx do
    ids = [to_string(ctx.pulsa.id), to_string(ctx.bill.id)]

    popup =
      Index
      |> mount_live(ctx.admin)
      |> event("tick", %{"ids" => ids})
      |> event("filter", %{"search" => "", "category" => "pulsa"})
      |> event("open_ticked")

    assert text(popup) =~ "Atur untung Pulsa Contoh"
  end

  test "the page and the export keep the operator's cost and margin", %{conn: conn} = ctx do
    socket =
      Index
      |> mount_live(ctx.admin)
      |> event("open", %{"id" => ctx.pulsa.id})
      |> save(%{"margin_type" => "amount", "margin_value" => "1.600"})

    refute inspect(socket.assigns, limit: :infinity, printable_limit: :infinity) =~ "10150"

    conn = conn |> log_in_user(ctx.admin) |> get("/admin/services/export.xlsx")
    {:ok, files} = :zip.unzip(response(conn, 200), [:memory])
    xml = Map.new(files, fn {n, c} -> {to_string(n), c} end)["xl/worksheets/sheet1.xml"]
    assert xml =~ "Harga usaha"
    assert xml =~ "<v>10400.00</v>"
    assert xml =~ "<v>12000.00</v>"
    refute xml =~ "10150"
    refute xml =~ "<v>250.00</v>"
  end

  test "the operator is told when a product in use can't be deleted", ctx do
    Index
    |> mount_live(ctx.admin)
    |> event("open", %{"id" => ctx.pulsa.id})
    |> save(%{"margin_type" => "amount", "margin_value" => "1.600"})

    socket =
      PlatformLive.CentralServices
      |> mount_live(ctx.operator, action: :index)
      |> event("delete", %{"id" => ctx.pulsa.id})

    assert flash(socket, :error) == "Produk ini sudah dipakai usaha. Nonaktifkan saja."
  end

  describe "with the operator's default margin" do
    setup ctx do
      {:ok, _} = CentralServices.set_default_margin(ctx.operator, "1000")
      :ok
    end

    test "what isn't set is sold at it, and says so", ctx do
      page = Index |> mount_live(ctx.admin) |> text()
      assert page =~ "dijual dengan untung bawaan Rp 1.000 dari pengelola Zahlungs"
      assert page =~ "Harga jual Rp 11.400"
      assert page =~ "Untung Rp 1.000 (bawaan)"
      assert page =~ "Harga usaha + Rp 1.000 per bulan (bawaan)"
      assert page =~ "Ubah untung"
      refute page =~ "Belum diatur"
      refute page =~ "10.150"
      refute page =~ "tidak muncul di kasir"
    end

    test "changing it makes it the admin's own, also at the same amount", ctx do
      popup = Index |> mount_live(ctx.admin) |> event("open", %{"id" => ctx.pulsa.id})
      assert html(popup) =~ ~s(value="1.000")
      socket = save(popup, %{"margin_type" => "amount", "margin_value" => "1.000"})

      {:ok, _} = CentralServices.set_default_margin(ctx.operator, "3000")
      [pulsa] = Services.list_products(category: "pulsa")
      refute pulsa.default_margin
      assert {:ok, %{price: price}} = Services.price_for(pulsa, nil)
      assert Decimal.equal?(price, 11_400)
      refute socket |> event("filter", %{"category" => "pulsa"}) |> text() =~ "(bawaan)"
    end

    test "is stopped and sold again without setting a margin", ctx do
      socket =
        Index
        |> mount_live(ctx.admin)
        |> event("sell", %{"id" => ctx.pulsa.id, "on" => "false"})

      assert text(socket) =~ "Tidak dijual"
      assert Services.list_products(category: "pulsa", active: true) == []
      event(socket, "sell", %{"id" => ctx.pulsa.id, "on" => "true"})
      assert [%{default_margin: true}] = Services.list_products(category: "pulsa", active: true)
    end

    test "the ticked ones go back to it", ctx do
      ids = [ctx.pulsa.id, ctx.bill.id]
      {:ok, 2} = Services.CentralCatalog.set_margins(ctx.admin, ids, margins())
      socket = mount_live(Index, ctx.admin)
      refute text(socket) =~ "(bawaan)"
      assert flash(event(socket, "use_default"), :error) =~ "Centang produk"

      socket = event(socket, "tick", %{"ids" => Enum.map(ids, &to_string/1)})
      assert text(socket) =~ "Kembalikan ke bawaan (2)"
      assert html(socket) =~ "Untung 2 produk diganti untung bawaan Rp 1.000?"
      socket = event(socket, "use_default")
      assert flash(socket, :info) == "2 produk mengikuti untung bawaan."
      assert text(socket) =~ "Untung Rp 1.000 (bawaan)"
      assert MapSet.size(socket.assigns.ticked) == 0
    end

    test "emptied meanwhile, nothing goes back to it", ctx do
      {:ok, 1} = Services.CentralCatalog.set_margins(ctx.admin, [ctx.pulsa.id], margins())
      socket = Index |> mount_live(ctx.admin) |> event("tick", %{"ids" => ["#{ctx.pulsa.id}"]})
      {:ok, _} = CentralServices.set_default_margin(ctx.operator, "")
      socket = event(socket, "use_default")
      assert flash(socket, :error) == "Produknya sudah berubah. Periksa daftarnya lagi."
      refute text(socket) =~ "Kembalikan ke bawaan"
      assert [%{default_margin: false}] = Services.list_products()
    end

    test "own accounts have nothing of it", ctx do
      {:ok, _} = CentralServices.set_source(ctx.operator, ctx.org.id, "own")
      api_account_fixture()
      page = Index |> mount_live(ctx.admin) |> text()
      assert page =~ "Belum diatur"
      refute page =~ "bawaan"
    end

    test "the export has them, without the operator's cost", %{conn: conn} = ctx do
      conn = conn |> log_in_user(ctx.admin) |> get("/admin/services/export.xlsx")
      {:ok, files} = :zip.unzip(response(conn, 200), [:memory])
      xml = Map.new(files, fn {n, c} -> {to_string(n), c} end)["xl/worksheets/sheet1.xml"]
      assert xml =~ "Rupiah (bawaan)"
      assert xml =~ "<v>11400.00</v>"
      refute xml =~ "10150"
      refute xml =~ "<v>250.00</v>"
    end
  end
end
