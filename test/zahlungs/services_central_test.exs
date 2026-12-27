defmodule Zahlungs.ServicesCentralTest do
  @moduledoc """
  Selling the platform operator's services: through its SBI account (the stub
  client, never SBI) and against the organization's prepaid balance.
  """
  # Not async: the operator's products and account are the whole platform's.
  use Zahlungs.DataCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.CentralServicesFixtures
  import Zahlungs.ServicesFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{Accounts, CentralServices, Services, ServiceWallets, Shifts}
  alias Zahlungs.Services.{CentralCatalog, Inquiry, Transaction}
  alias Zahlungs.Services.Provider.Sbi.StubClient

  @secret "Saldo Rp 7.654.321 tidak cukup"

  setup do
    clear_central_services()
    org = default_org()
    operator = superadmin_fixture()
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    central_account_fixture(operator)
    switch(operator, org, "central")

    central = central_product_fixture(operator, %{"name" => "Pulsa Contoh"})
    margins = %{"margin_type" => "amount", "margin_value" => "1600", "bill_fee" => "1500"}
    margins = Map.put(margins, "price_rounding", "0")
    {:ok, 1} = CentralCatalog.set_margins(admin, [central.id], margins)
    [product] = Services.list_products()

    %{
      operator: operator,
      org: org,
      admin: admin,
      central: central,
      margins: margins,
      product: product,
      cashier: user_on_shift_fixture()
    }
  end

  defp switch(operator, org, source),
    do: {:ok, _} = CentralServices.set_source(operator, org.id, source)

  defp top_up(ctx, amount),
    do: {:ok, _} = ServiceWallets.top_up(ctx.operator, ctx.org.id, %{"amount" => "#{amount}"})

  defp balance(ctx), do: Decimal.to_integer(ServiceWallets.balance(ctx.org.id))

  # Newest first, without the top-ups.
  defp moves(ctx) do
    for e <- ServiceWallets.list_entries(ctx.org.id), e.kind != "topup", do: e.kind
  end

  defp record(ctx, attrs \\ %{}, user \\ nil) do
    Services.record(
      user || ctx.cashier,
      ctx.product.id,
      Map.merge(
        %{
          "customer_ref" => "081234567890",
          "payment_method" => "cash",
          "amount_paid" => "200000"
        },
        attrs
      )
    )
  end

  defp ok(data), do: {:ok, 200, %{"status" => "success", "code" => 200, "data" => data}}
  defp refused(message), do: {:ok, 200, %{"status" => "failed", "message" => message}}

  defp success(cost \\ "10150"),
    do: ok(%{"status" => 1, "ref_2" => "S1", "total_payment" => cost, "msg" => "SUKSES SN:123."})

  # The row as it is now, with what is only the operator's.
  defp row(%{id: id}) do
    Repo.one!(
      from t in Transaction,
        where: t.id == ^id,
        select_merge: %{provider_cost: t.provider_cost, provider_note: t.provider_note}
    )
  end

  defp same(decimal, number), do: Decimal.equal?(decimal, Decimal.new(number))

  describe "recording" do
    test "goes through the operator's account and cuts harga usaha", ctx do
      top_up(ctx, 50_000)
      StubClient.expect("topup", success())
      ServiceWallets.subscribe(ctx.org.id)

      assert {:ok, service} = record(ctx, %{"expected_price" => "12000"})
      service = row(service)
      assert {service.source, service.channel, service.status} == {"central", "api", "success"}
      assert service.deposit_account_id == nil
      assert service.token_sn == "123"
      assert same(service.price, 12_000)
      assert same(service.cost, 10_400)
      assert same(service.quoted_cost, 10_400)
      assert same(service.provider_cost, 10_150)
      assert service.wallet_charged

      assert balance(ctx) == 39_600
      assert moves(ctx) == ["service"]
      id = ctx.org.id
      assert_received {:service_wallet_changed, ^id}

      assert [{"topup", %{"mmid" => "M1", "product_code" => code}, _}] = StubClient.requests()
      assert code == ctx.central.provider_code
    end

    test "with exactly enough it is sold, a rupiah short it isn't", ctx do
      top_up(ctx, 10_400 + 10_399)
      StubClient.expect("topup", success())
      assert {:ok, _} = record(ctx)

      assert record(ctx) == {:error, :insufficient_balance}
      assert balance(ctx) == 10_399
      assert moves(ctx) == ["service"]
      assert Repo.aggregate(where(Transaction, user_id: ^ctx.cashier.id), :count) == 1
      assert length(StubClient.requests()) == 1
    end

    test "what SBI really charges is the operator's, not the organization's", ctx do
      top_up(ctx, 10_400)
      StubClient.expect("topup", success("10999"))
      {:ok, service} = record(ctx)
      service = row(service)
      assert same(service.provider_cost, 10_999)
      assert same(service.cost, 10_400)
      assert balance(ctx) == 0
      assert Repo.get!(Services.Product, ctx.product.id).provider_price == nil
    end

    test "a product off sale or dearer since is refused", ctx do
      top_up(ctx, 50_000)

      {:ok, _} =
        CentralServices.update_product(ctx.operator, ctx.central, %{"margin_value" => 350})

      assert record(ctx, %{"expected_price" => "12000"}) == {:error, :price_changed}

      :ok = CentralCatalog.set_selling(ctx.admin, ctx.central.id, false)
      assert record(ctx) == {:error, :product_unavailable}
      :ok = CentralCatalog.set_selling(ctx.admin, ctx.central.id, true)

      {:ok, _} = CentralServices.update_product(ctx.operator, ctx.central, %{"active" => false})
      assert record(ctx) == {:error, :product_unavailable}
      {:ok, _} = CentralServices.update_product(ctx.operator, ctx.central, %{"active" => true})

      Repo.update_all("central_service_products", set: [provider_status: "gangguan"])
      assert record(ctx) == {:error, :product_unavailable}
      assert balance(ctx) == 50_000
    end

    test "a typed product is sold on an own account only, a linked one on both", ctx do
      top_up(ctx, 50_000)
      own = service_product_fixture()
      assert record(%{ctx | product: own}) == {:error, :product_unavailable}

      switch(ctx.operator, ctx.org, "own")
      assign_account(default_store(), deposit_account_fixture())

      assert {:ok, %{source: "own", channel: "manual"} = linked} =
               record(ctx, %{"expected_price" => "11750"})

      assert same(linked.cost, 10_150)
      assert row(linked).provider_cost == nil
      assert {:ok, %{source: "own", channel: "manual"}} = record(%{ctx | product: own})
      assert balance(ctx) == 50_000
    end
  end

  describe "a linked product on an own api account" do
    setup ctx do
      switch(ctx.operator, ctx.org, "own")
      assign_account(default_store(), api_account_fixture())
      :ok
    end

    # Pending at the fake provider, so the test brings the answer.
    defp settled(ctx, cost) do
      {:ok, service} = record(ctx, %{"customer_ref" => "081234567899"})
      answer = %{status: :success, token_sn: "SN1", actual_cost: Decimal.new(cost)}
      {:ok, service} = Services.apply_result(service.id, answer)
      service
    end

    defp marked, do: Services.list_products() |> hd() |> Map.fetch!(:provider_price)

    # The database keeps whole seconds: the operator's change is a minute before
    # (or after) what SBI last charged.
    defp operator_changed(ctx, seconds, cost) do
      at =
        NaiveDateTime.utc_now() |> NaiveDateTime.add(seconds) |> NaiveDateTime.truncate(:second)

      Repo.update_all(where("central_service_products", id: ^ctx.central.id),
        set: [cost: Decimal.new(cost), updated_at: at]
      )
    end

    test "a bill leaves the operator's fee out", ctx do
      bill = central_bill_fixture(ctx.operator)
      {:ok, 1} = CentralCatalog.set_margins(ctx.admin, [bill.id], ctx.margins)
      [product] = Services.list_products(category: "tagihan")

      # 3 months of 245.000, then 1.500 × 3.
      {:ok, inquiry} = Services.inquire(ctx.cashier, product.id, "530011223331")
      assert %{price: price, cost: cost} = Services.inquiry_price(inquiry)
      assert same(price, 739_500)
      assert same(cost, 735_000)

      assert {:ok, service} =
               record(%{ctx | product: product}, %{
                 "inquiry_id" => "#{inquiry.id}",
                 "amount_paid" => "800000",
                 "expected_price" => "739500"
               })

      service = row(service)
      assert service.source == "own"
      assert same(service.price, 739_500)
      assert same(service.cost, 735_000)
      assert service.provider_cost == nil
    end

    test "the operator's new cost while the screen is open is refused", ctx do
      {:ok, _} = CentralServices.update_product(ctx.operator, ctx.central, %{"cost" => "10250"})
      assert record(ctx, %{"expected_price" => "11750"}) == {:error, :price_changed}
      assert {:ok, _} = record(ctx, %{"expected_price" => "11850"})
    end

    test "an actual cost above the operator's marks it, one at or under doesn't", ctx do
      operator_changed(ctx, -60, "10150")
      assert same(settled(ctx, "10150").cost, 10_150)
      assert marked() == nil
      assert same(settled(ctx, "10500").cost, 10_500)
      assert same(marked(), 10_500)

      switch(ctx.operator, ctx.org, "central")
      assert marked() == nil
    end

    test "the mark ends with the operator's next change, also when SBI is cheaper later", ctx do
      operator_changed(ctx, -60, "10150")
      settled(ctx, "10500")
      operator_changed(ctx, 60, "10500")
      assert marked() == nil
      operator_changed(ctx, 120, "10200")
      assert marked() == nil
    end

    test "a bill's actual cost never marks it", ctx do
      bill = central_bill_fixture(ctx.operator)
      {:ok, 1} = CentralCatalog.set_margins(ctx.admin, [bill.id], ctx.margins)
      [product] = Services.list_products(category: "tagihan")
      {:ok, inquiry} = Services.inquire(ctx.cashier, product.id, "530011223349")
      pay = %{"inquiry_id" => "#{inquiry.id}", "amount_paid" => "300000"}
      {:ok, service} = record(%{ctx | product: product}, pay)
      answer = %{status: :success, token_sn: "SN1", actual_cost: Decimal.new("246000")}
      {:ok, _} = Services.apply_result(service.id, answer)
      assert Repo.get!(Services.Product, product.id).provider_price == nil
    end
  end

  describe "a bill" do
    setup ctx do
      bill = central_bill_fixture(ctx.operator, %{"ask_months" => true})
      {:ok, 1} = CentralCatalog.set_margins(ctx.admin, [bill.id], ctx.margins)
      [product] = Services.list_products(category: "tagihan")

      StubClient.expect(
        "inquiry",
        ok(%{
          "ref_2" => "S9",
          "status" => 1,
          "price" => "100000",
          "admin" => "2500",
          "total_payment" => "102500",
          "msg" => "SUKSES",
          "detail" => %{"data_1" => "Budi"}
        })
      )

      %{bill: product}
    end

    defp inquire(ctx),
      do: Services.inquire(ctx.cashier, ctx.bill.id, "123456789012", months: "2")

    test "is priced per month on SBI's total, which stays the operator's", ctx do
      top_up(ctx, 200_000)
      assert {:ok, inquiry} = inquire(ctx)
      assert inquiry.customer_name == "Budi"
      assert inquiry.provider_total == nil
      assert inquiry.provider_admin == nil

      # 102.500 + 500 × 2, then + 1.500 × 2.
      assert %{price: price, cost: cost} = Services.inquiry_price(inquiry)
      assert same(cost, 103_500)
      assert same(price, 106_500)

      StubClient.expect("payment", success("102500"))

      assert {:ok, service} =
               record(%{ctx | product: ctx.bill}, %{"inquiry_id" => "#{inquiry.id}"})

      service = row(service)
      assert same(service.price, 106_500)
      assert same(service.cost, 103_500)
      assert same(service.provider_cost, 102_500)
      assert balance(ctx) == 96_500
    end

    test "too dear for the balance, it can still be paid after a top-up", ctx do
      top_up(ctx, 1_000)
      {:ok, inquiry} = inquire(ctx)
      pay = %{"inquiry_id" => "#{inquiry.id}"}
      assert record(%{ctx | product: ctx.bill}, pay) == {:error, :insufficient_balance}
      assert Repo.get!(Inquiry, inquiry.id).used_at == nil

      top_up(ctx, 200_000)
      StubClient.expect("payment", success("102500"))
      assert {:ok, _} = record(%{ctx | product: ctx.bill}, pay)
    end

    test "checked before the organization was switched can't be paid after", ctx do
      top_up(ctx, 200_000)
      {:ok, inquiry} = inquire(ctx)
      switch(ctx.operator, ctx.org, "own")
      assign_account(default_store(), api_account_fixture())
      own = api_product_fixture()

      Repo.update_all(where(Inquiry, id: ^inquiry.id), set: [service_product_id: own.id])

      assert record(%{ctx | product: own}, %{"inquiry_id" => "#{inquiry.id}"}) ==
               {:error, :inquiry_expired}
    end
  end

  test "SBI's refusal of a check keeps its words from the cashier", ctx do
    token =
      central_product_fixture(ctx.operator, %{"category" => "token_pln", "name" => "Token Contoh"})

    {:ok, 1} = CentralCatalog.set_margins(ctx.admin, [token.id], ctx.margins)
    [token] = Services.list_products(category: "token_pln")

    StubClient.expect("inquiry", refused("GAGAL, RC:96. KET:#{@secret}"))

    assert {:error, {:rejected, message}} =
             Services.inquire(ctx.cashier, token.id, "123456789012")

    refute message =~ "7.654"
    assert message =~ "Hubungi pengelola Zahlungs"

    StubClient.expect("inquiry", refused("GAGAL, RC:16. Blokir"))

    assert Services.inquire(ctx.cashier, token.id, "123456789012") ==
             {:error, {:rejected, "Nomor meter diblokir."}}
  end

  describe "the result" do
    test "a failure gives the balance back once, the customer's money waits", ctx do
      top_up(ctx, 10_400)
      StubClient.expect("topup", refused("GAGAL, RC:96. KET:#{@secret}"))
      {:ok, service} = record(ctx)
      service = row(service)

      assert service.status == "failed"
      assert service.provider_message == "Gagal di penyedia"
      assert service.provider_note =~ "7.654.321"
      refute service.wallet_charged
      assert balance(ctx) == 10_400

      failed = %{status: :failed, message: "lagi"}
      assert {:ok, :already_final} = Services.apply_result(service.id, failed)
      assert balance(ctx) == 10_400
      assert moves(ctx) == ["service_return", "service"]

      assert [%{id: id}] = Services.list_refunds_due(store_scope())
      assert id == service.id
      assert {:ok, _} = Services.confirm_refund(service, ctx.cashier)
      assert balance(ctx) == 10_400
    end

    test "no answer leaves it cut, and a refund by SBI gives it back", ctx do
      top_up(ctx, 10_400)
      StubClient.expect("topup", {:error, :timeout})
      {:ok, service} = record(ctx)
      service = row(service)
      assert service.status == "processing"
      assert service.provider_message == "Belum ada jawaban penyedia"
      assert balance(ctx) == 0

      StubClient.expect("status", ok(%{"status" => 11, "msg" => "GAGAL, #{@secret}"}))
      assert {:ok, %{status: "failed"}} = Services.check_status(service.id)
      assert balance(ctx) == 10_400
    end

    test "one that contradicts a final status waits for review, the balance as it was", ctx do
      top_up(ctx, 10_400)
      StubClient.expect("topup", success())
      {:ok, service} = record(ctx)

      {:ok, _} = Services.apply_result(service.id, %{status: :refunded, message: @secret})
      held = row(service)
      assert {held.status, held.review_reason} == {"success", "Penyedia melaporkan refund"}
      assert held.provider_note == @secret
      assert balance(ctx) == 0
    end

    test "is settled through the account that sent it, whatever the organization uses now",
         ctx do
      top_up(ctx, 10_400)
      StubClient.expect("topup", {:error, :timeout})
      {:ok, service} = record(ctx)
      switch(ctx.operator, ctx.org, "own")

      StubClient.expect("status", ok(%{"status" => 11, "msg" => "GAGAL, RC:96. habis"}))
      assert {:ok, %{status: "failed"}} = Services.check_status(service.id)
      assert balance(ctx) == 10_400
      assert {"status", %{"mmid" => "M1"}, _} = List.last(StubClient.requests())
    end

    test "an own service still processing isn't touched by the switch", ctx do
      switch(ctx.operator, ctx.org, "own")
      assign_account(default_store(), api_account_fixture())
      own = service_product_fixture(%{provider_code: "X"})
      # The fake provider answers a number ending in 9 as pending.
      {:ok, service} = record(%{ctx | product: own}, %{"customer_ref" => "081234567899"})
      switch(ctx.operator, ctx.org, "central")

      assert {:ok, _} = Services.apply_result(service.id, %{status: :failed, message: "habis"})
      assert row(service).provider_message == "habis"
      assert moves(ctx) == []
    end
  end

  describe "SBI's callback" do
    setup ctx do
      top_up(ctx, 10_400)
      StubClient.expect("topup", {:error, :timeout})
      {:ok, service} = record(ctx)

      ips = Application.get_env(:zahlungs, Zahlungs.Services.Provider.Sbi)[:callback_ips]

      %{
        service: service,
        ip: hd(ips),
        params: %{"ref_1" => service.ref_id, "status" => 11, "msg" => "GAGAL, RC:96. habis"}
      }
    end

    test "with the operator's password settles the service", ctx do
      headers = %{"rqid" => "rahasia-uji", "x-zahlungs-client-ip" => ctx.ip}
      assert Services.handle_ref_callback(ctx.params, headers) == {:ok, :applied}
      assert Services.handle_ref_callback(ctx.params, headers) == {:ok, :already_final}
      assert row(ctx.service).status == "failed"
      assert balance(ctx) == 10_400
    end

    test "with an organization's own password doesn't", ctx do
      headers = %{"rqid" => "punya-usaha", "x-zahlungs-client-ip" => ctx.ip}

      deposit_account_fixture(%{
        mode: "api",
        provider: "sbi",
        credentials: %{"member_id" => "M9", "pin" => "1", "password" => "punya-usaha"}
      })

      assert Services.handle_ref_callback(ctx.params, headers) == {:error, :invalid_signature}
      assert balance(ctx) == 0
    end
  end

  test "an organization can't settle, correct or review it: that is the operator's", ctx do
    top_up(ctx, 10_400)
    StubClient.expect("topup", {:error, :timeout})
    {:ok, service} = record(ctx)
    old = NaiveDateTime.add(service.inserted_at, -3600)
    Repo.update_all(where(Transaction, id: ^service.id), set: [inserted_at: old])
    service = row(service)

    assert Services.mark_failed(service, ctx.admin, "uji") == {:error, :central}
    assert Services.mark_success(service, ctx.admin, "123") == {:error, :central}

    {:ok, _} = Services.apply_result(service.id, %{status: :success})
    done = row(service)
    refute Services.correctable?(done)
    assert Services.correct_status(ctx.admin, done, "failed", "uji") == {:error, :central}

    assert Services.recheck_row(ctx.admin, %{ours: done, theirs: nil}) == {:error, :central}

    {:ok, _} = Services.apply_result(service.id, %{status: :refunded})
    assert Services.resolve_review(row(service), ctx.admin, :refund) == {:error, :central}
    assert balance(ctx) == 0
    assert row(service).status == "success"
  end

  test "the shift's cash and the store's channel don't care whose account it is", ctx do
    top_up(ctx, 10_400)
    StubClient.expect("topup", success())
    {:ok, service} = record(ctx)
    shift = Shifts.current_shift(ctx.cashier)
    assert same(Shifts.expected_cash(shift), 12_000)

    # No deposit account at all: it still sells.
    store = Zahlungs.Stores.get_store!(service.store_id)
    assert store.deposit_account_id == nil
    assert Services.sales_channel(store) == "api"
    switch(ctx.operator, ctx.org, "own")
    assert Services.sales_channel(store) == nil
    assert Services.sales_channel(assign_account(store, deposit_account_fixture())) == "manual"
  end

  describe "a product at the operator's default margin" do
    setup ctx do
      {:ok, _} = CentralServices.set_default_margin(ctx.operator, "1000")
      unset = central_product_fixture(ctx.operator, %{"name" => "Pulsa Bawaan"})
      Map.merge(ctx, %{unset: unset, product: %{id: "pusat-#{unset.id}"}})
    end

    defp rows(central),
      do: Repo.all(where(Services.Product, central_product_id: ^central.id))

    defp count_services, do: Repo.aggregate(Transaction, :count)

    test "is sold, its row made once", ctx do
      top_up(ctx, 20_800)
      StubClient.expect("topup", success())
      assert {:ok, service} = record(ctx, %{"expected_price" => "11400"})
      assert same(service.price, 11_400)
      assert same(service.cost, 10_400)
      assert balance(ctx) == 10_400
      assert [%{id: id, default_margin: true, active: true} = made] = rows(ctx.unset)
      # What a release from before the default margin would sell it at.
      assert same(made.margin_value, 1_000)
      assert service.service_product_id == id

      # The screen still holds the key it had before the row was there.
      StubClient.expect("topup", success())
      assert {:ok, %{service_product_id: ^id}} = record(ctx)
      assert [_] = rows(ctx.unset)
      assert balance(ctx) == 0
    end

    test "earns the cashier commission on the default margin", ctx do
      rates = %{"pulsa" => %{"kind" => "percent", "value" => "50"}}
      {:ok, _} = Services.save_commission_rates(ctx.admin, rates)
      top_up(ctx, 10_400)
      StubClient.expect("topup", success())
      {:ok, service} = record(ctx)
      assert same(Services.commission(row(service)), 500)
    end

    test "is refused without leaving a row", ctx do
      assert record(ctx) == {:error, :insufficient_balance}
      assert rows(ctx.unset) == []
    end

    test "changed or emptied meanwhile, nothing is charged", ctx do
      top_up(ctx, 20_800)
      services = count_services()
      {:ok, _} = CentralServices.set_default_margin(ctx.operator, "2000")
      assert record(ctx, %{"expected_price" => "11400"}) == {:error, :price_changed}
      {:ok, _} = CentralServices.set_default_margin(ctx.operator, "")
      assert record(ctx, %{"expected_price" => "11400"}) == {:error, :product_unavailable}
      assert {balance(ctx), count_services()} == {20_800, services}
    end

    test "only a real key of a product on sale is taken", ctx do
      top_up(ctx, 20_800)
      off = central_product_fixture(ctx.operator, %{"active" => "false"})

      for id <-
            ["pusat-", "pusat-abc", "pusat--1", "pusat-1x", "pusat-0", "pusat-#{off.id}"] ++
              ["99999999999999999999999", "pusat-99999999999999999999999"] do
        assert record(%{ctx | product: %{id: id}}) == {:error, :product_unavailable}
        assert Services.inquire(ctx.cashier, id, "123456789012") == {:error, :product_unavailable}
      end

      switch(ctx.operator, ctx.org, "own")
      assign_account(default_store(), api_account_fixture())
      assert record(ctx) == {:error, :product_unavailable}
      assert rows(ctx.unset) == []
    end

    test "a bill of 3 months is checked, then paid", ctx do
      top_up(ctx, 400_000)
      bill = central_bill_fixture(ctx.operator, %{"ask_months" => true})
      ctx = %{ctx | product: %{id: "pusat-#{bill.id}"}}

      StubClient.expect(
        "inquiry",
        ok(%{
          "ref_2" => "S9",
          "status" => 1,
          "price" => "300000",
          "admin" => "7500",
          "total_payment" => "307500",
          "msg" => "SUKSES",
          "detail" => %{"data_1" => "Budi"}
        })
      )

      assert {:ok, inquiry} =
               Services.inquire(ctx.cashier, ctx.product.id, "123456789012", months: "3")

      assert [%{id: id, api_extra_fee: fee}] = rows(bill)
      assert same(fee, 1_000)
      assert Repo.get!(Inquiry, inquiry.id).service_product_id == id

      # 307.500 + 500 × 3, then + 1.000 × 3.
      assert %{price: price, cost: cost} = Services.inquiry_price(inquiry)
      assert same(cost, 309_000)
      assert same(price, 312_000)
      pay = %{"inquiry_id" => "#{inquiry.id}", "amount_paid" => "400000"}

      {:ok, _} = CentralServices.set_default_margin(ctx.operator, "2000")
      dearer = Map.put(pay, "expected_price", "312000")
      assert record(ctx, dearer) == {:error, :price_changed}
      assert Repo.get!(Inquiry, inquiry.id).used_at == nil
      {:ok, _} = CentralServices.set_default_margin(ctx.operator, "1000")

      StubClient.expect("payment", success("307500"))
      assert {:ok, service} = record(ctx, dearer)
      assert same(service.price, 312_000)
      assert balance(ctx) == 91_000
    end

    test "a refused check leaves no row, an owner check does", ctx do
      top_up(ctx, 20_800)

      token =
        central_product_fixture(ctx.operator, %{"category" => "token_pln", "name" => "Token"})

      ctx = %{ctx | product: %{id: "pusat-#{token.id}"}}
      StubClient.expect("inquiry", refused("GAGAL, RC:16. Blokir"))

      assert {:error, {:rejected, _}} =
               Services.inquire(ctx.cashier, ctx.product.id, "123456789012")

      assert rows(token) == []

      StubClient.expect(
        "inquiry",
        ok(%{
          "ref_2" => "S1",
          "status" => 1,
          "msg" => "SUKSES",
          "detail" => %{"data_1" => "Budi"}
        })
      )

      assert {:ok, inquiry} = Services.inquire(ctx.cashier, ctx.product.id, "123456789012")
      StubClient.expect("topup", success())
      assert {:ok, service} = record(ctx, %{"inquiry_id" => "#{inquiry.id}"})
      assert same(service.price, 11_400)
      assert [_] = rows(token)
    end
  end
end
