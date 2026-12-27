defmodule ZahlungsWeb.ServiceLiveCentralTest do
  @moduledoc """
  An organization on central services: what its cashier and admin see, and what
  of the platform operator's they never do.
  """
  # Not async: the operator's products and account are the whole platform's.
  use ZahlungsWeb.ConnCase, async: false

  import Ecto.Query
  import Zahlungs.AccountsFixtures
  import Zahlungs.CentralServicesFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Accounts, CentralServices, Repo, Services, ServiceWallets}
  alias Zahlungs.Services.{CentralCatalog, CentralDesk, Transaction}
  alias Zahlungs.Services.Provider.Sbi.StubClient
  alias ZahlungsWeb.ServiceLive

  # The operator's cost, what SBI charged in the end, and SBI's own words.
  @secrets ["10.157", "10157", "10.173", "10173", "7.654.321", "7654321"]

  setup do
    clear_central_services()
    operator = superadmin_fixture()
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    central_account_fixture(operator)
    {:ok, _} = CentralServices.set_source(operator, default_org().id, "central")

    pulsa =
      central_product_fixture(operator, %{
        "name" => "Pulsa Contoh",
        "cost" => "10157",
        "margin_value" => "243"
      })

    bill = central_bill_fixture(operator, %{"name" => "Tagihan Contoh"})
    _no_margin = central_product_fixture(operator, %{"name" => "Pulsa Tanpa Margin"})

    margins = %{
      "margin_type" => "amount",
      "margin_value" => "1600",
      "bill_fee" => "1500",
      "price_rounding" => "0"
    }

    {:ok, 2} = CentralCatalog.set_margins(admin, [pulsa.id, bill.id], margins)
    %{operator: operator, admin: admin, cashier: user_on_shift_fixture(), bill: bill}
  end

  defp top_up(ctx, amount) do
    attrs = %{"amount" => "#{amount}"}
    {:ok, _} = ServiceWallets.top_up(ctx.operator, default_org().id, attrs)
  end

  defp screen(user, category \\ "pulsa"),
    do: ServiceLive.Index |> mount_live(user) |> event("set_category", %{"category" => category})

  defp choose(socket) do
    [product] = socket.assigns.products
    event(socket, "select", %{"id" => product.id})
  end

  @pay %{"customer_ref" => "081234567890", "payment_method" => "cash", "amount_paid" => "12000"}

  defp pay(socket),
    do: socket |> event("review", %{"service" => @pay}) |> event("confirm_record")

  test "a switch by the operator reaches the open screen", ctx do
    top_up(ctx, 50_000)
    socket = ServiceLive.Index |> mount_live(ctx.cashier, connected: true) |> choose()
    socket = event(socket, "review", %{"service" => @pay})
    assert socket.assigns.confirming
    org_id = default_org().id

    {:ok, _} = CentralServices.set_source(ctx.operator, org_id, "own")
    assert_received {:selling_changed, ^org_id} = message
    socket = info(socket, message)
    refute socket.assigns.confirming
    refute socket.assigns.selected
    assert socket.assigns.products == []
    assert flash(socket, :error) =~ "diatur ulang pengelola"
    assert html(socket) =~ "Layanan belum aktif di toko ini"

    # The same source again is no news.
    {:ok, _} = CentralServices.set_source(ctx.operator, org_id, "own")
    refute_received {:selling_changed, _}

    {:ok, _} = CentralServices.set_source(ctx.operator, org_id, "central")
    assert_received {:selling_changed, ^org_id} = message
    socket = info(socket, message)
    assert [%{name: "Pulsa Contoh"}] = socket.assigns.products
    refute html(socket) =~ "Layanan belum aktif di toko ini"
  end

  defp record(ctx, user \\ nil) do
    [product] = Services.list_products(category: "pulsa")
    {:ok, service} = Services.record(user || ctx.cashier, product.id, @pay)
    Repo.get!(Transaction, service.id)
  end

  defp ok(data), do: {:ok, 200, %{"status" => "success", "code" => 200, "data" => data}}

  defp success, do: ok(%{"status" => 1, "total_payment" => "10173", "msg" => "SUKSES SN:123."})

  defp failure,
    do: ok(%{"status" => 11, "msg" => "GAGAL, RC:96. KET:Saldo Rp 7.654.321 tidak cukup"})

  defp review(ctx) do
    StubClient.expect("topup", success())
    service = record(ctx)

    {:ok, _} =
      Services.apply_result(service.id, %{status: :refunded, message: "Saldo Rp 7.654.321"})

    service
  end

  describe "the cashier" do
    test "sells the products with a margin, without a deposit account", ctx do
      top_up(ctx, 50_000)
      socket = screen(ctx.cashier)
      rendered = html(socket)
      assert rendered =~ "Pulsa Contoh"
      assert rendered =~ "Rp 12.000"
      refute rendered =~ "Tanpa Margin"
      refute rendered =~ "Layanan belum aktif di toko ini"

      StubClient.expect("topup", success())
      sold = socket |> choose() |> pay()
      assert flash(sold, :info)
      refute sold.assigns.confirming
    end

    test "is told the balance is short, without any amount", ctx do
      top_up(ctx, 10_399)
      socket = ctx.cashier |> screen() |> choose() |> pay()

      assert flash(socket, :error) == "Saldo tidak cukup, hubungi admin."
      refute socket.assigns.confirming
      refute html(socket) =~ "10.399"
      assert StubClient.requests() == []
    end

    test "checks a bill first and sees one admin fee, not SBI's", ctx do
      StubClient.expect(
        "inquiry",
        ok(%{
          "ref_2" => "S9",
          "status" => 1,
          "price" => "100000",
          "admin" => "2519",
          "total_payment" => "102519",
          "msg" => "SUKSES",
          "detail" => %{"data_1" => "Budi"}
        })
      )

      socket = ctx.cashier |> screen("tagihan") |> choose()
      assert html(socket) =~ "Cek tagihan"
      socket = event(socket, "inquire", %{"service" => %{"customer_ref" => "123456789012"}})

      rendered = html(socket)
      assert rendered =~ "Budi"
      # 102.519 + 500 + 1.500
      assert rendered =~ "Rp 104.519"
      assert rendered =~ "Biaya admin"
      assert rendered =~ "Rp 4.519"
      refute rendered =~ "Admin penyedia"
      refute rendered =~ "2.519"
      refute rendered =~ "102.519"

      # The operator raises its fee meanwhile: the old price isn't said to be the
      # new one, and the bill has to be checked again.
      top_up(ctx, 200_000)

      {:ok, _} =
        CentralServices.update_product(ctx.operator, ctx.bill, %{"margin_value" => "900"})

      bill_pay = Map.merge(@pay, %{"customer_ref" => "123456789012", "amount_paid" => "200000"})
      socket = socket |> event("review", %{"service" => bill_pay}) |> event("confirm_record")

      assert flash(socket, :error) =~ "berubah. Cek tagihan lagi"
      refute flash(socket, :error) =~ "104.519"
      assert socket.assigns.inquiry == nil
      assert html(socket) =~ "Cek tagihan"
    end
  end

  test "an admin can't mark one by hand: after 10 minutes, ask the operator", ctx do
    top_up(ctx, 10_400)
    admin = ctx.admin
    shift_fixture(admin)
    StubClient.expect("topup", {:error, :timeout})
    service = record(ctx, admin)
    refute html(screen(admin)) =~ "Hubungi pengelola Zahlungs."

    old = NaiveDateTime.add(service.inserted_at, -3600)
    Repo.update_all(where(Transaction, id: ^service.id), set: [inserted_at: old, sent_at: old])

    socket = screen(admin)
    rendered = html(socket)
    assert rendered =~ "Hubungi pengelola Zahlungs."
    refute rendered =~ "Alasan gagal"

    refused =
      event(socket, "mark_failed", %{"transaction_id" => "#{service.id}", "reason" => "uji"})

    assert flash(refused, :error) == "Hubungi pengelola Zahlungs."
  end

  test "an admin can't correct or review one, and Home doesn't ask them to", ctx do
    top_up(ctx, 10_400)
    service = review(ctx)

    rendered = ServiceLive.History |> mount_live(ctx.admin) |> html()
    assert rendered =~ service.code
    refute rendered =~ "Koreksi status"
    assert rendered =~ "pengelola Zahlungs akan meninjau"
    refute rendered =~ "admin akan meninjau"
    assert html(screen(ctx.cashier)) =~ "pengelola Zahlungs akan meninjau"

    assert Zahlungs.Home.admin_overview(store_scope()).actions[:in_review] == 0
  end

  test "a correction is by pengelola Zahlungs, without a name", %{conn: conn} = ctx do
    top_up(ctx, 10_400)
    StubClient.expect("topup", success())
    service = record(ctx)
    set = [name: "Nama Pengelola"]
    Repo.update_all(from(u in "users", where: u.id == ^ctx.operator.id), set: set)

    act = &CentralDesk.act(ctx.operator, service.id, &1, %{"reason" => "alasan uji"})
    {:ok, _} = act.("correct_failed")
    history = conn |> log_in_user(ctx.admin) |> get("/services/history") |> html_response(200)
    assert history =~ "Dikoreksi pengelola Zahlungs"
    assert history =~ "alasan uji"

    {:ok, _} = act.("correct_success")

    for path <- [
          "/services/history",
          "/admin/service-balance",
          "/services",
          "/services/#{service.id}/receipt"
        ] do
      page = conn |> log_in_user(ctx.admin) |> get(path) |> html_response(200)

      for secret <- ["Nama Pengelola", ctx.operator.email | @secrets],
          do: refute(page =~ secret, "#{secret} on #{path}")
    end
  end

  test "a cashier's home offers Layanan without a deposit account", %{conn: conn} = ctx do
    home = fn ->
      page = conn |> log_in_user(ctx.cashier) |> get("/home") |> html_response(200)
      [shortcuts] = Regex.run(~r{<nav[^>]*id="cashier-shortcuts".*?</nav>}s, page)
      shortcuts
    end

    assert home.() =~ "Komisi saya"

    {:ok, _} = CentralServices.set_source(ctx.operator, default_org().id, "own")
    refute home.() =~ "Komisi saya"
  end

  test "the operator's cost and SBI's words are nowhere", %{conn: conn} = ctx do
    top_up(ctx, 100_000)
    StubClient.expect("topup", success())
    sold = record(ctx)
    StubClient.expect("topup", failure())
    failed = record(ctx)
    assert failed.status == "failed"
    reviewed = review(ctx)

    # The secrets are there to be leaked.
    assert Repo.all(from t in Transaction, where: t.id == ^failed.id, select: t.provider_note) !=
             [nil]

    paths = [
      {ctx.cashier, "/services"},
      {ctx.cashier, "/services/history"},
      {ctx.cashier, "/services/#{sold.id}/receipt"},
      {ctx.cashier, "/services/#{reviewed.id}/receipt"},
      {ctx.cashier, "/commissions"},
      {ctx.admin, "/home"},
      {ctx.admin, "/services/history"},
      {ctx.admin, "/reports/services"},
      {ctx.admin, "/reports/commissions"},
      {ctx.admin, "/admin/services"},
      {ctx.admin, "/admin/service-balance"}
    ]

    for {user, path} <- paths do
      page = conn |> log_in_user(user) |> get(path) |> html_response(200)
      for secret <- @secrets, do: refute(page =~ secret, "#{secret} on #{path}")
    end

    rendered = html(screen(ctx.cashier))
    for secret <- @secrets, do: refute(rendered =~ secret)
    assert rendered =~ "Gagal di penyedia"

    # Nor in what a log or an error report would print of a service.
    for service <- Services.list_transactions(store_scope()),
        secret <- @secrets do
      refute inspect(service, limit: :infinity) =~ secret
      refute inspect(Map.from_struct(service), limit: :infinity) =~ secret
    end

    {:ok, files} =
      conn
      |> log_in_user(ctx.admin)
      |> get("/admin/services/export.xlsx")
      |> response(200)
      |> :zip.unzip([:memory])

    for {_name, content} <- files, secret <- @secrets, do: refute(content =~ secret)
  end

  describe "at the operator's default margin" do
    setup ctx do
      {:ok, _} = CentralServices.set_default_margin(ctx.operator, "1000")
      :ok
    end

    defp choose_unset(socket) do
      product = Enum.find(socket.assigns.products, &(&1.name == "Pulsa Tanpa Margin"))
      event(socket, "select", %{"id" => product.id})
    end

    defp rows do
      Repo.all(from p in Services.Product, where: p.default_margin, select: p.id)
    end

    # Harga usaha 10.400.
    test "an unset product is sold twice from one screen", ctx do
      top_up(ctx, 50_000)
      socket = ctx.cashier |> screen() |> choose_unset()
      assert html(socket) =~ "Rp 11.400"
      refute html(socket) =~ "bawaan"

      StubClient.expect("topup", success())
      socket = pay(socket)
      assert flash(socket, :info)
      assert [_] = rows()

      StubClient.expect("topup", success())
      assert socket |> choose_unset() |> pay() |> flash(:info)
      assert [_] = rows()
      services = Services.list_transactions(store_scope())
      assert Enum.map(services, &Decimal.to_integer(&1.price)) == [11_400, 11_400]
    end

    test "a new price is told, also once the product has its row", ctx do
      top_up(ctx, 50_000)
      StubClient.expect("topup", success())
      socket = ctx.cashier |> screen() |> choose_unset() |> pay()
      {:ok, _} = CentralServices.set_default_margin(ctx.operator, "2000")

      socket = socket |> choose_unset() |> pay()
      assert flash(socket, :error) =~ "Harga Pulsa Tanpa Margin berubah menjadi Rp 12.400"
      assert socket.assigns.selected.name == "Pulsa Tanpa Margin"

      assert length(Regex.scan(~r/aria-pressed="true"[^>]*phx-click="[^"]*select/, html(socket))) ==
               1
    end

    test "emptied while the popup is open, nothing is sold", ctx do
      top_up(ctx, 50_000)
      socket = ctx.cashier |> screen() |> choose_unset() |> event("review", %{"service" => @pay})
      {:ok, _} = CentralServices.set_default_margin(ctx.operator, "")
      socket = event(socket, "confirm_record")
      assert flash(socket, :error)
      assert Services.list_transactions(store_scope()) == []
      assert rows() == []
    end

    test "says who can fill an empty list", ctx do
      page = html(screen(ctx.cashier, "paket_data"))
      assert page =~ "Belum ada produk Paket data yang dijual."
      refute page =~ "Admin mengatur untungnya"
    end

    test "the operator's cost stays hidden", %{conn: conn} = ctx do
      for {user, path} <- [{ctx.cashier, "/services"}, {ctx.admin, "/admin/services"}] do
        page = conn |> log_in_user(user) |> get(path) |> html_response(200)
        for secret <- ["10.150", "10150" | @secrets], do: refute(page =~ secret)
      end
    end
  end
end
