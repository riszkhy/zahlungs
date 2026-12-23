defmodule Zahlungs.Services.CentralCatalogTest do
  # Not async: the operator's products and account are the whole platform's.
  use Zahlungs.DataCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.CentralServicesFixtures
  import Zahlungs.ServicesFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{Accounts, CentralServices, Services}
  alias Zahlungs.Services.CentralCatalog

  setup do
    clear_central_services()
    org = default_org()
    operator = superadmin_fixture()
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    central_account_fixture(operator)
    {:ok, _} = CentralServices.set_source(operator, org.id, "central")
    %{operator: operator, admin: admin, org: org}
  end

  defp margins(attrs \\ %{}) do
    Map.merge(
      %{
        "margin_type" => "amount",
        "margin_value" => "1600",
        "price_rounding" => "0",
        "bill_fee" => "1500"
      },
      attrs
    )
  end

  defp price(product) do
    {:ok, %{price: price}} = Services.price_for(product, nil)
    Decimal.to_string(price, :normal)
  end

  defp same(a, b), do: Decimal.equal?(a, Decimal.new(b))

  test "the selling price is harga usaha and the organization's margin", ctx do
    central = central_product_fixture(ctx.operator)
    assert CentralCatalog.set_margins(ctx.admin, [central.id], margins()) == {:ok, 1}

    assert [product] = Services.list_products(active: true, category: "pulsa")
    assert product.name == central.name
    assert product.provider_code == central.provider_code
    assert same(product.cost, "10400")
    assert price(product) == "12000.00"

    # Dearer from the operator: dearer at the till, by itself.
    {:ok, _} = CentralServices.update_product(ctx.operator, central, %{"margin_value" => "350"})
    assert [product] = Services.list_products()
    assert price(product) == "12100.00"
  end

  test "a percent is of harga usaha, cents and all, then rounded up", ctx do
    central = central_product_fixture(ctx.operator, %{"margin_value" => "250.50"})
    percent = margins(%{"margin_type" => "percent", "margin_value" => "2.5"})
    {:ok, 1} = CentralCatalog.set_margins(ctx.admin, [central.id], percent)

    # 10400.50 + 261 (260.0125 up to the rupiah)
    assert [product] = Services.list_products()
    assert price(product) == "10661.50"

    {:ok, 1} =
      CentralCatalog.set_margins(
        ctx.admin,
        [central.id],
        Map.put(percent, "price_rounding", "500")
      )

    assert [product] = Services.list_products()
    assert price(product) |> Decimal.new() |> same("11000")
  end

  test "a bill: SBI's total, the operator's fee, then the organization's, per month", ctx do
    bill = central_bill_fixture(ctx.operator)
    {:ok, 1} = CentralCatalog.set_margins(ctx.admin, [bill.id], margins())
    assert [product] = Services.list_products(category: "tagihan")

    assert %{price: price, cost: cost} =
             CentralCatalog.bill_price(product, Decimal.new(102_500), 2)

    assert same(cost, "103500")
    assert same(price, "106500")
  end

  test "each source shows only its own products, back as they were", ctx do
    own = service_product_fixture(%{name: "Pulsa milik sendiri"})
    central = central_product_fixture(ctx.operator)
    {:ok, 1} = CentralCatalog.set_margins(ctx.admin, [central.id], margins())

    assert [%{name: name}] = Services.list_products()
    assert name == central.name
    assert Services.count_products() == 1

    {:ok, _} = CentralServices.set_source(ctx.operator, ctx.org.id, "own")
    assert [%{id: id, name: "Pulsa milik sendiri"}] = Services.list_products()
    assert id == own.id
    assert Services.count_products() == 1

    link = Repo.get_by!(Services.Product, central_product_id: central.id)
    assert_raise Ecto.NoResultsError, fn -> Services.get_product!(link.id) end
  end

  test "stopped by either side it isn't sold, and its margin stays", ctx do
    central = central_product_fixture(ctx.operator)
    unset = central_product_fixture(ctx.operator)
    {:ok, 1} = CentralCatalog.set_margins(ctx.admin, [central.id], margins())

    assert :ok = CentralCatalog.set_selling(ctx.admin, central.id, false)
    assert Services.list_products(active: true) == []

    # A new margin doesn't put it back on sale.
    {:ok, 1} =
      CentralCatalog.set_margins(ctx.admin, [central.id], margins(%{"margin_value" => "1700"}))

    assert Services.list_products(active: true) == []

    assert :ok = CentralCatalog.set_selling(ctx.admin, central.id, true)
    assert [product] = Services.list_products(active: true)
    assert price(product) == "12100.00"

    {:ok, _} = CentralServices.update_product(ctx.operator, central, %{"active" => "false"})
    assert Services.list_products() == []
    {:ok, offers} = CentralCatalog.offers(ctx.admin)
    assert Enum.map(offers, & &1.central_id) == [unset.id]

    assert CentralCatalog.set_selling(ctx.admin, unset.id, true) == {:error, :unavailable}
  end

  test "the offers say what isn't set, and never the operator's cost or margin", ctx do
    a = central_product_fixture(ctx.operator, %{"name" => "Contoh A"})
    b = central_product_fixture(ctx.operator, %{"name" => "Contoh B"})
    bill = central_bill_fixture(ctx.operator, %{"name" => "Contoh C"})
    {:ok, 1} = CentralCatalog.set_margins(ctx.admin, [a.id], margins())

    assert {:ok, [first, second, third] = offers} = CentralCatalog.offers(ctx.admin)
    assert {first.central_id, second.central_id, third.central_id} == {a.id, b.id, bill.id}
    assert %{product: %Services.Product{active: true}} = first
    assert %{product: nil} = second
    assert same(second.business_price, "10400")
    assert third.business_price == nil
    refute inspect(offers) =~ "10150"
    refute inspect(offers) =~ ~s("250)

    assert {:ok, [%{name: "Contoh B"}]} = CentralCatalog.offers(ctx.admin, search: "contoh b")
    assert {:ok, [%{name: "Contoh C"}]} = CentralCatalog.offers(ctx.admin, category: "tagihan")
  end

  test "several at once are all or nothing", ctx do
    a = central_product_fixture(ctx.operator)
    bill = central_bill_fixture(ctx.operator)
    off = central_product_fixture(ctx.operator, %{"active" => "false"})

    assert CentralCatalog.set_margins(ctx.admin, [a.id, off.id], margins()) ==
             {:error, :unavailable}

    assert CentralCatalog.set_margins(ctx.admin, [], margins()) == {:error, :none_chosen}

    for wrong <- ["", "-5", "10.123"] do
      assert {:error, %Ecto.Changeset{errors: [{:margin_value, _} | _]}} =
               CentralCatalog.set_margins(
                 ctx.admin,
                 [a.id, bill.id],
                 margins(%{"margin_value" => wrong})
               )

      assert {:error, %Ecto.Changeset{errors: [{:api_extra_fee, _} | _]}} =
               CentralCatalog.set_margins(
                 ctx.admin,
                 [a.id, bill.id],
                 margins(%{"bill_fee" => wrong})
               )
    end

    assert Services.list_products() == []
    assert CentralCatalog.set_margins(ctx.admin, [a.id, bill.id, a.id], margins()) == {:ok, 2}
  end

  test "only an admin, by the role in the database, of an organization on central", ctx do
    central = central_product_fixture(ctx.operator)
    cashier = user_fixture()

    for user <- [cashier, %{cashier | role: "admin"}] do
      assert CentralCatalog.set_margins(user, [central.id], margins()) == {:error, :not_admin}
      assert CentralCatalog.set_selling(user, central.id, true) == {:error, :not_admin}
      assert CentralCatalog.offers(user) == {:error, :not_admin}
    end

    {:ok, _} = CentralServices.set_source(ctx.operator, ctx.org.id, "own")

    assert CentralCatalog.set_margins(ctx.admin, [central.id], margins()) ==
             {:error, :not_central}

    assert CentralCatalog.offers(ctx.admin) == {:error, :not_central}
  end

  test "each organization has its own margin", ctx do
    central = central_product_fixture(ctx.operator)
    {:ok, 1} = CentralCatalog.set_margins(ctx.admin, [central.id], margins())
    other = organization_fixture()
    {:ok, _} = CentralServices.set_source(ctx.operator, other.id, "central")

    in_org(other, fn ->
      assert Services.list_products() == []
      {:ok, theirs} = Accounts.set_user_role(user_fixture(store_id: nil), "admin")
      two = margins(%{"margin_value" => "2000"})
      {:ok, 1} = CentralCatalog.set_margins(theirs, [central.id], two)
      assert [product] = Services.list_products()
      assert price(product) == "12400.00"
    end)

    assert [product] = Services.list_products()
    assert price(product) == "12000.00"
  end

  test "a product an organization has priced can't be deleted, nor copied back", ctx do
    central = central_product_fixture(ctx.operator)
    {:ok, 1} = CentralCatalog.set_margins(ctx.admin, [central.id], margins())

    assert CentralServices.delete_product(ctx.operator, central) == {:error, :in_use}
    assert {:ok, _} = CentralServices.get_product(ctx.operator, central.id)

    {:ok, copyable} = CentralServices.copyable(ctx.operator, ctx.org.id)
    assert {copyable.products, copyable.without_code, copyable.already} == {[], 0, 0}
  end
end
