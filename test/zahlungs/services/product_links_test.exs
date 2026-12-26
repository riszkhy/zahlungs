defmodule Zahlungs.Services.ProductLinksTest do
  @moduledoc """
  An organization's typed products tied to the operator's by their code: what
  the migration does, the list shown before it, and the way back.
  """
  use Zahlungs.DataCase, async: false

  import ExUnit.CaptureIO
  import Zahlungs.AccountsFixtures
  import Zahlungs.CentralServicesFixtures
  import Zahlungs.ServicesFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{CentralServices, Services}
  alias Zahlungs.Services.{CentralCatalog, Product, ProductLinks}

  @columns ~w(id organization_id name category provider_code cost margin_type margin_value
              api_extra_fee price_rounding active deleted_at central_product_id updated_at)a

  setup do
    clear_central_services()
    operator = superadmin_fixture()
    {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
    org = default_org()
    deposit_account_fixture()
    %{operator: operator, admin: admin, org: org}
  end

  # Whatever the shared database has besides these rows isn't linked: the
  # operator's list was emptied.
  defp rows, do: Product |> order_by(:id) |> Repo.all() |> Enum.map(&Map.take(&1, @columns))
  defp row(%{id: id}), do: Enum.find(rows(), &(&1.id == id))
  defp names, do: Enum.map(Services.list_products(), & &1.name)

  defp preview(org), do: Enum.find(ProductLinks.preview(), &(&1.organization == org.name))

  defp same(decimal, number), do: Decimal.equal?(decimal, Decimal.new(number))

  # The operator's product as it was before products were linked on saving.
  defp central(ctx, attrs) do
    code = attrs["provider_code"]
    product = central_product_fixture(ctx.operator, Map.delete(attrs, "provider_code"))
    query = where("central_service_products", id: ^product.id)
    Repo.update_all(query, set: [provider_code: code])
    %{product | provider_code: code}
  end

  test "links by code and touches nothing else", ctx do
    lower = service_product_fixture(%{provider_code: "t10 ", price_rounding: 500, active: false})
    upper = service_product_fixture(%{provider_code: "D20", category: "paket_data"})
    t10 = central(ctx, %{"provider_code" => "T10"})
    d20 = central(ctx, %{"provider_code" => "d20", "category" => "paket_data"})
    before = {row(lower), row(upper)}

    assert ProductLinks.link_all() == {:ok, %{linked: 2, dropped: 0}}

    assert {row(lower), row(upper)} ==
             {%{elem(before, 0) | central_product_id: t10.id},
              %{elem(before, 1) | central_product_id: d20.id}}

    assert ProductLinks.link_all() == {:ok, %{linked: 0, dropped: 0}}
  end

  test "leaves what has no twin on sale as it is", ctx do
    central(ctx, %{"provider_code" => "OFF", "active" => "false"})
    central(ctx, %{"provider_code" => "BILL", "category" => "tagihan"})
    central(ctx, %{"provider_code" => "GONE"})

    service_product_fixture()
    service_product_fixture(%{provider_code: "NONE"})
    service_product_fixture(%{provider_code: "OFF"})
    service_product_fixture(%{provider_code: "BILL"})
    gone = service_product_fixture(%{provider_code: "GONE"})
    delete_service_product(gone)

    before = rows()
    assert ProductLinks.link_all() == {:ok, %{linked: 0, dropped: 0}}
    assert rows() == before
    assert length(names()) == 4
  end

  test "gives each organization its own link", ctx do
    mine = service_product_fixture(%{provider_code: "T10", margin_value: "1000"})
    other = organization_fixture()

    theirs =
      in_org(other, fn ->
        deposit_account_fixture()
        service_product_fixture(%{provider_code: "T10", margin_value: "2000"})
      end)

    central(ctx, %{"provider_code" => "T10", "name" => "Pulsa Pusat"})
    assert ProductLinks.link_all() == {:ok, %{linked: 2, dropped: 0}}

    assert [%{id: id, name: "Pulsa Pusat"} = product] = Services.list_products()
    assert {id, same(product.margin_value, 1000)} == {mine.id, true}
    assert [%{id: id} = product] = in_org(other, fn -> Services.list_products() end)
    assert {id, same(product.margin_value, 2000)} == {theirs.id, true}
  end

  describe "two typed products with one code" do
    setup ctx do
      assign_account(default_store(), deposit_account_fixture())
      cashier = user_fixture()
      shift_fixture(cashier, "0")
      older = service_product_fixture(%{provider_code: "T10"})
      newer = service_product_fixture(%{provider_code: "t10"})
      Map.merge(ctx, %{cashier: cashier, older: older, newer: newer})
    end

    defp link_t10(ctx) do
      central(ctx, %{"provider_code" => "T10"})
      assert ProductLinks.link_all() == {:ok, %{linked: 1, dropped: 1}}
      assert [%{id: kept}] = Services.list_products()
      kept
    end

    test "the last one sold is kept, the other's services stay", ctx do
      first = service_fixture(ctx.cashier, ctx.newer)
      service_fixture(ctx.cashier, ctx.older)
      assert link_t10(ctx) == ctx.older.id
      scope = scope(ctx.admin)
      assert first.id in Enum.map(Services.list_transactions(scope, []), & &1.id)
    end

    test "one on sale goes before the last one sold", ctx do
      service_fixture(ctx.cashier, ctx.older)
      change_service_product(ctx.older, %{active: false})
      assert link_t10(ctx) == ctx.newer.id
    end

    test "never sold, the newer is kept", ctx do
      assert link_t10(ctx) == ctx.newer.id
    end

    test "one priced from the operator's list already goes before both", ctx do
      central = central(ctx, %{"provider_code" => "T10"})
      margins = %{"margin_type" => "amount", "margin_value" => "900", "price_rounding" => "0"}
      {:ok, 1} = CentralCatalog.set_margins(ctx.admin, [central.id], margins)

      # Told beforehand: 12.000 becomes 11.050, or ends while that one is off sale.
      assert [%{to: to}, %{to: to}] = preview(ctx.org).dropped
      assert same(to, 11_050)
      :ok = CentralCatalog.set_selling(ctx.admin, central.id, false)
      assert [%{to: :off}, %{to: :off}] = preview(ctx.org).dropped
      assert capture_io(&Release.preview_service_products/0) =~ "Rp 12.000 → tidak dijual"

      assert ProductLinks.link_all() == {:ok, %{linked: 0, dropped: 2}}
      assert [product] = Services.list_products()
      assert same(product.margin_value, 900)
    end
  end

  describe "on an own api account" do
    setup ctx do
      api_store_fixture()
      cashier = user_fixture()
      shift_fixture(cashier, "0")
      {:ok, _} = Services.save_commission_rates(ctx.admin, commission())
      Map.put(ctx, :cashier, cashier)
    end

    defp commission,
      do: Map.new(Services.Product.categories(), &{&1, %{"kind" => "percent", "value" => "10"}})

    defp sell(ctx, product, number, inquire?) do
      attrs = %{"customer_ref" => number, "amount_paid" => "900000"}

      attrs =
        if inquire? do
          {:ok, inquiry} = Services.inquire(ctx.cashier, product.id, number)
          Map.put(attrs, "inquiry_id", "#{inquiry.id}")
        else
          attrs
        end

      {:ok, service} = Services.record(ctx.cashier, product.id, attrs)
      service = Repo.reload!(service)

      %{
        price: Decimal.to_integer(service.price),
        cost: Decimal.to_integer(service.cost),
        percent: Decimal.to_string(service.commission_percent),
        commission: service |> Services.commission() |> Decimal.to_integer()
      }
    end

    test "what was sold is sold the same after", ctx do
      pulsa = service_product_fixture(%{provider_code: "T10"})

      data =
        service_product_fixture(%{
          category: "paket_data",
          provider_code: "D20",
          cost: "20150",
          margin_type: "percent",
          margin_value: "5",
          price_rounding: 500
        })

      token =
        service_product_fixture(%{
          category: "token_pln",
          provider_code: "P20",
          cost: "20100",
          margin_value: "1400",
          owner_check: false
        })

      bill = api_product_fixture()

      sell_all = fn ->
        [
          sell(ctx, pulsa, "081234567891", false),
          sell(ctx, data, "081234567891", false),
          sell(ctx, token, "530011223341", false),
          sell(ctx, bill, "530011223341", true),
          sell(ctx, bill, "530011223331", true)
        ]
      end

      before = sell_all.()
      assert Enum.map(before, & &1.price) == [12_000, 21_500, 21_500, 248_000, 744_000]
      assert Enum.map(before, & &1.commission) == [185, 135, 140, 300, 900]

      central(ctx, %{"provider_code" => "T10"})
      data = %{"provider_code" => "D20", "category" => "paket_data", "cost" => "20150"}
      central(ctx, data)

      central(ctx, %{
        "provider_code" => "P20",
        "category" => "token_pln",
        "cost" => "20100",
        "owner_check" => "false"
      })

      central(ctx, %{
        "provider_code" => "PLNPASCA",
        "category" => "tagihan",
        "cost" => "2500",
        "margin_value" => "500"
      })

      assert ProductLinks.link_all() == {:ok, %{linked: 4, dropped: 0}}
      assert sell_all.() == before
      assert preview(ctx.org) == nil
    end

    test "a bill checked before is paid after at the price of the check", ctx do
      bill = api_product_fixture()
      {:ok, inquiry} = Services.inquire(ctx.cashier, bill.id, "530011223331")
      central(ctx, %{"provider_code" => "PLNPASCA", "category" => "tagihan"})
      assert ProductLinks.link_all() == {:ok, %{linked: 1, dropped: 0}}

      assert {:ok, service} =
               Services.record(ctx.cashier, bill.id, %{
                 "customer_ref" => "530011223331",
                 "inquiry_id" => "#{inquiry.id}",
                 "expected_price" => "744000",
                 "amount_paid" => "744000"
               })

      assert same(service.price, 744_000)
      assert same(service.cost, 735_000)
    end
  end

  test "the preview tells what will change, and changes nothing", ctx do
    dearer = service_product_fixture(%{name: "Pulsa A", provider_code: "T10"})
    service_product_fixture(%{name: "Pulsa A lama", provider_code: "T10", active: false})
    moved = service_product_fixture(%{name: "Data B", provider_code: "D20", owner_check: true})
    service_product_fixture(%{name: "Token C", provider_code: "P20", category: "token_pln"})
    service_product_fixture(%{name: "Pulsa D", provider_code: "G10"})
    service_product_fixture(%{name: "Tanpa kode"})

    central(ctx, %{"provider_code" => "T10", "cost" => "10250"})
    central(ctx, %{"provider_code" => "D20", "category" => "paket_data"})
    token = %{"provider_code" => "P20", "category" => "token_pln", "owner_check" => "false"}
    central(ctx, token)
    down = central(ctx, %{"provider_code" => "G10"})
    down = where("central_service_products", id: ^down.id)
    Repo.update_all(down, set: [provider_status: "gangguan"])

    before = rows()
    assert %{linked: 4, left: 1} = plan = preview(ctx.org)
    assert [%{name: "Pulsa A", code: "T10", from: from, to: to}] = plan.prices
    assert {same(from, 12_000), same(to, 12_100)} == {true, true}
    assert plan.categories == [%{name: "Data B", code: "D20", from: "pulsa", to: "paket_data"}]
    assert plan.checks == [%{name: "Token C", code: "P20"}]
    assert plan.blocked == [%{name: "Pulsa D", code: "G10"}]
    assert [%{name: "Pulsa A lama", code: "T10", from: from, to: to}] = plan.dropped
    assert {same(from, 12_000), same(to, 12_100)} == {true, true}
    assert rows() == before

    printed = capture_io(fn -> Release.preview_service_products() end)
    assert printed =~ ctx.org.name
    assert printed =~ "Rp 12.000 → Rp 12.100"
    assert printed =~ "Pulsa → Paket data"

    assert {:ok, %{linked: linked, dropped: 1}} = ProductLinks.link_all()
    assert linked == plan.linked
    products = Map.new(Services.list_products(), &{&1.id, &1})
    assert {:ok, %{price: price}} = Services.price_for(products[dearer.id], nil)
    assert same(price, 12_100)
    assert products[moved.id].category == "paket_data"
  end

  test "an organization on central services is told what goes on sale", ctx do
    service_product_fixture(%{name: "Pulsa A", provider_code: "T10"})
    service_product_fixture(%{name: "Pulsa B", provider_code: "T20", active: false})
    central(ctx, %{"provider_code" => "T10"})
    central(ctx, %{"provider_code" => "T20"})
    central_account_fixture(ctx.operator)
    {:ok, _} = CentralServices.set_source(ctx.operator, ctx.org.id, "central")

    assert [%{name: "Pulsa A", from: nil, to: to}] = preview(ctx.org).prices
    # Harga usaha 10.400, then the organization's 1.850.
    assert same(to, 12_250)
    {:ok, _} = ProductLinks.link_all()
    assert [product] = Services.list_products(active: true)
    assert {:ok, %{price: price}} = Services.price_for(product, nil)
    assert same(price, 12_250)
  end

  test "the way back restores every row", ctx do
    kept = service_product_fixture(%{provider_code: "T10"})
    dropped = service_product_fixture(%{provider_code: "T10", active: false})
    deleted = service_product_fixture(%{provider_code: "T10"})
    delete_service_product(deleted)
    central(ctx, %{"provider_code" => "T10"})
    fresh = central(ctx, %{"provider_code" => "NEW"})
    margins = %{"margin_type" => "amount", "margin_value" => "900", "price_rounding" => "0"}
    {:ok, 1} = CentralCatalog.set_margins(ctx.admin, [fresh.id], margins)

    before = rows()
    assert ProductLinks.link_all() == {:ok, %{linked: 1, dropped: 1}}
    refute row(dropped).deleted_at == nil
    refute row(kept).central_product_id == nil

    assert {:ok, %{unlinked: 1, restored: 1}} = ProductLinks.unlink_all()
    assert rows() == before
    assert Repo.get_by!(Product, central_product_id: fresh.id)
    assert row(deleted).deleted_at
  end

  test "with nothing to link the command says so", ctx do
    service_product_fixture(%{provider_code: "T10"})
    printed = capture_io(fn -> Release.preview_service_products() end)
    assert printed =~ "Tidak ada produk yang disambungkan."
    assert %{linked: 0, left: 1} = preview(ctx.org)
  end
end
