defmodule Zahlungs.Services.CentralCatalogTest do
  # Not async: the operator's products and account are the whole platform's.
  use Zahlungs.DataCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.CentralServicesFixtures
  import Zahlungs.ServicesFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{Accounts, CentralServices, Deposits, Services}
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

  defp switch(ctx, source) do
    if source == "own" and Deposits.list_active_accounts() == [], do: deposit_account_fixture()
    {:ok, _} = CentralServices.set_source(ctx.operator, ctx.org.id, source)
  end

  defp names(opts \\ []), do: opts |> Services.list_products() |> Enum.map(& &1.name)

  test "on its own account the cost is the operator's, without the operator's margin", ctx do
    central = central_product_fixture(ctx.operator)
    {:ok, 1} = CentralCatalog.set_margins(ctx.admin, [central.id], margins())

    for {source, cost, price} <- [
          {"own", "10150", "11750.00"},
          {"central", "10400", "12000.00"},
          {"own", "10150", "11750.00"}
        ] do
      switch(ctx, source)
      assert [product] = Services.list_products()
      assert same(product.cost, cost)
      assert price(product) == price
    end
  end

  test "an own account sells linked and typed products together, central only the linked", ctx do
    service_product_fixture(%{name: "Pulsa B"})
    a = central_product_fixture(ctx.operator, %{"name" => "pulsa a"})
    c = central_product_fixture(ctx.operator, %{"name" => "Pulsa C"})
    data = central_product_fixture(ctx.operator, %{"name" => "Data", "category" => "paket_data"})
    {:ok, 3} = CentralCatalog.set_margins(ctx.admin, [a.id, c.id, data.id], margins())
    :ok = CentralCatalog.set_selling(ctx.admin, c.id, false)

    assert names() == ["Data", "pulsa a", "Pulsa C"]

    switch(ctx, "own")
    assert names() == ["Data", "pulsa a", "Pulsa B", "Pulsa C"]
    assert names(category: "pulsa") == ["pulsa a", "Pulsa B", "Pulsa C"]
    assert names(category: "pulsa", active: true) == ["pulsa a", "Pulsa B"]
  end

  test "without an active deposit account the operator's products aren't shown", ctx do
    central = central_product_fixture(ctx.operator)
    {:ok, 1} = CentralCatalog.set_margins(ctx.admin, [central.id], margins())
    {:ok, _} = CentralServices.set_source(ctx.operator, ctx.org.id, "own")
    service_product_fixture(%{name: "Pulsa Lama"})

    account = deposit_account_fixture(%{active: false})
    assert CentralCatalog.offers(ctx.admin) == {:error, :no_deposit_account}
    assert names() == ["Pulsa Lama"]

    change_deposit_account(account, %{active: true})
    assert {:ok, [_]} = CentralCatalog.offers(ctx.admin)
    assert length(names()) == 2
  end

  test "the operator's edit reaches an own account", ctx do
    switch(ctx, "own")
    central = central_product_fixture(ctx.operator)
    {:ok, 1} = CentralCatalog.set_margins(ctx.admin, [central.id], margins())

    {:ok, _} =
      CentralServices.update_product(ctx.operator, central, %{
        "name" => "Data Contoh",
        "category" => "paket_data",
        "provider_code" => "D1"
      })

    Repo.update_all("central_service_products", set: [provider_status: "gangguan"])

    assert [%{name: "Data Contoh", category: "paket_data"} = product] = Services.list_products()
    assert {product.provider_code, product.provider_status} == {"D1", "gangguan"}

    {:ok, central} = CentralServices.get_product(ctx.operator, central.id)
    {:ok, central} = CentralServices.update_product(ctx.operator, central, %{"active" => "false"})
    assert Services.list_products() == []
    {:ok, _} = CentralServices.update_product(ctx.operator, central, %{"active" => "true"})
    assert [product] = Services.list_products()
    assert price(product) == "11750.00"
  end

  test "the offers on an own account show the operator's cost, not harga usaha", ctx do
    switch(ctx, "own")
    central = central_product_fixture(ctx.operator, %{"name" => "Contoh A"})
    central_bill_fixture(ctx.operator, %{"name" => "Contoh B"})
    {:ok, 1} = CentralCatalog.set_margins(ctx.admin, [central.id], margins())

    assert {:ok, [pulsa, bill] = offers} = CentralCatalog.offers(ctx.admin)
    assert same(pulsa.cost, "10150")
    assert same(pulsa.product.cost, "10150")
    assert bill.cost == nil
    refute inspect(offers) =~ "10400"
    refute inspect(offers) =~ ~s("250)
  end

  test "typed products are only taken off sale, put back or deleted", ctx do
    switch(ctx, "own")
    typed = service_product_fixture(%{name: "Lama 100%", provider_code: "OLD_1"})
    service_product_fixture(%{name: "Lama lain", category: "paket_data"})
    central = central_product_fixture(ctx.operator)
    {:ok, 1} = CentralCatalog.set_margins(ctx.admin, [central.id], margins())
    link = Repo.get_by!(Services.Product, central_product_id: central.id)
    theirs = in_org(organization_fixture(), fn -> service_product_fixture() end)

    unlinked = fn opts ->
      {:ok, products} = CentralCatalog.unlinked(ctx.admin, opts)
      Enum.map(products, & &1.name)
    end

    assert unlinked.([]) == ["Lama 100%", "Lama lain"]
    assert unlinked.(search: "0%") == ["Lama 100%"]
    assert unlinked.(search: "d_1") == ["Lama 100%"]
    assert unlinked.(search: "a%l") == []
    assert unlinked.(category: "paket_data") == ["Lama lain"]

    assert :ok = CentralCatalog.set_unlinked_selling(ctx.admin, typed.id, false)
    refute "Lama 100%" in names(active: true)
    assert price(Enum.find(Services.list_products(), &(&1.id == typed.id))) == "12000.00"
    assert :ok = CentralCatalog.set_unlinked_selling(ctx.admin, typed.id, true)
    assert "Lama 100%" in names(active: true)

    for id <- [link.id, theirs.id, 0] do
      assert CentralCatalog.set_unlinked_selling(ctx.admin, id, false) == {:error, :unavailable}
      assert CentralCatalog.delete_unlinked(ctx.admin, id) == {:error, :unavailable}
    end

    cashier = user_fixture()

    for user <- [cashier, %{cashier | role: "admin"}] do
      assert CentralCatalog.unlinked(user) == {:error, :not_admin}
      assert CentralCatalog.set_unlinked_selling(user, typed.id, false) == {:error, :not_admin}
      assert CentralCatalog.delete_unlinked(user, typed.id) == {:error, :not_admin}
    end

    assert :ok = CentralCatalog.delete_unlinked(ctx.admin, typed.id)
    assert CentralCatalog.delete_unlinked(ctx.admin, typed.id) == {:error, :unavailable}
    refute "Lama 100%" in names()
    assert Repo.get!(Services.Product, typed.id).deleted_at

    switch(ctx, "central")
    assert CentralCatalog.unlinked(ctx.admin) == {:ok, []}
  end

  test "a bill's fee also counts when the bill is entered by hand", ctx do
    switch(ctx, "own")
    bill = central_bill_fixture(ctx.operator)
    fee = margins(%{"bill_fee" => "3000", "margin_type" => "percent", "margin_value" => "5"})
    {:ok, 1} = CentralCatalog.set_margins(ctx.admin, [bill.id], fee)

    assert [product] = Services.list_products()
    assert {:ok, %{price: price, cost: cost}} = Services.price_for(product, "100000")
    assert same(price, "103000")
    # The operator's note of SBI's admin fee: what the provider's app adds.
    assert same(cost, "102500")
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
    assert same(second.cost, "10400")
    assert third.cost == nil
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

  test "only an admin, by the role in the database", ctx do
    central = central_product_fixture(ctx.operator)
    cashier = user_fixture()

    for user <- [cashier, %{cashier | role: "admin"}] do
      assert CentralCatalog.set_margins(user, [central.id], margins()) == {:error, :not_admin}
      assert CentralCatalog.set_selling(user, central.id, true) == {:error, :not_admin}
      assert CentralCatalog.offers(user) == {:error, :not_admin}
    end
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

  describe "the operator's default margin" do
    # Harga usaha of the fixture: 10.400; a bill's fee: 500 per month.
    defp default(ctx, amount),
      do: {:ok, _} = CentralServices.set_default_margin(ctx.operator, amount)

    defp selling, do: Services.list_products(active: true)
    defp sold_at(product), do: product |> price() |> Decimal.new() |> Decimal.to_integer()

    test "sells what the admin hasn't set, at harga usaha and that margin", ctx do
      central = central_product_fixture(ctx.operator)
      key = "pusat-#{central.id}"
      assert selling() == []

      for {amount, price} <- [{"0", 10_400}, {"1000", 11_400}, {"500", 10_900}] do
        default(ctx, amount)
        assert [%{id: ^key, default_margin: true} = product] = selling()
        assert sold_at(product) == price
        assert %{id: ^key} = CentralCatalog.get_sellable(key, "central")
      end

      default(ctx, "")
      assert Services.list_products() == []
      assert CentralCatalog.get_sellable(key, "central") == nil
    end

    test "follows harga usaha, and what the operator turns off", ctx do
      central = central_product_fixture(ctx.operator)
      default(ctx, "1000")
      {:ok, _} = CentralServices.update_product(ctx.operator, central, %{"cost" => "20150"})
      assert [product] = selling()
      assert sold_at(product) == 21_400

      {:ok, _} = CentralServices.update_product(ctx.operator, central, %{"active" => "false"})
      assert selling() == []
      assert CentralCatalog.get_sellable("pusat-#{central.id}", "central") == nil
    end

    test "is per month on a bill", ctx do
      central_bill_fixture(ctx.operator)
      default(ctx, "1000")
      assert Services.list_products(category: "pulsa") == []
      assert [product] = Services.list_products(category: "tagihan")

      assert %{price: price, cost: cost} =
               CentralCatalog.bill_price(product, Decimal.new(100_000), 3)

      assert same(cost, "101500")
      assert same(price, "104500")
    end

    test "never touches the admin's own margin, until given back", ctx do
      central = central_product_fixture(ctx.operator)
      default(ctx, "1000")
      rounded = margins(%{"price_rounding" => "1000"})
      {:ok, 1} = CentralCatalog.set_margins(ctx.admin, [central.id], rounded)
      default(ctx, "3000")
      assert [%{default_margin: false} = product] = selling()
      assert sold_at(product) == 12_000

      assert CentralCatalog.use_default(ctx.admin, [central.id, central.id]) == {:ok, 1}
      assert [%{default_margin: true} = product] = selling()
      assert sold_at(product) == 13_400

      {:ok, 1} = CentralCatalog.set_margins(ctx.admin, [central.id], margins())
      assert [%{default_margin: false}] = selling()
    end

    test "never sells what the admin stopped", ctx do
      central = central_product_fixture(ctx.operator)
      default(ctx, "1000")
      assert CentralCatalog.set_selling(ctx.admin, central.id, false) == :ok
      default(ctx, "2000")
      assert CentralCatalog.use_default(ctx.admin, [central.id]) == {:ok, 1}
      assert selling() == []
      assert {:ok, [%{product: %{active: false}}]} = CentralCatalog.offers(ctx.admin)

      assert CentralCatalog.set_selling(ctx.admin, central.id, true) == :ok
      assert [product] = selling()
      assert sold_at(product) == 12_400
    end

    test "counts for nothing on own accounts", ctx do
      central = central_product_fixture(ctx.operator)
      default(ctx, "1000")
      :ok = CentralCatalog.set_selling(ctx.admin, central.id, false)
      :ok = CentralCatalog.set_selling(ctx.admin, central.id, true)
      assert [%{id: id}] = selling()

      switch(ctx, "own")
      assert Services.list_products() == []

      for key <- [id, "pusat-#{central.id}"],
          do: assert(CentralCatalog.get_sellable(key, "own") == nil)

      assert {:ok, [%{product: nil}]} = CentralCatalog.offers(ctx.admin)
      assert CentralCatalog.set_selling(ctx.admin, central.id, false) == {:error, :unavailable}
      assert CentralCatalog.use_default(ctx.admin, [central.id]) == {:error, :unavailable}

      switch(ctx, "central")
      assert [_] = selling()
    end

    test "is offered to the admin without the operator's cost or margin", ctx do
      central_product_fixture(ctx.operator, %{"name" => "Contoh A"})
      central_bill_fixture(ctx.operator, %{"name" => "Contoh B"})
      default(ctx, "1000")

      assert {:ok, [pulsa, bill] = offers} = CentralCatalog.offers(ctx.admin)
      assert %{default_margin: true, active: true} = pulsa.product
      assert sold_at(pulsa.product) == 11_400
      assert same(bill.product.api_extra_fee, "1000")
      refute inspect(offers) =~ "10150"
      refute inspect(offers) =~ ~s("250)
    end

    test "is given back all or nothing, by an admin", ctx do
      a = central_product_fixture(ctx.operator)
      off = central_product_fixture(ctx.operator, %{"active" => "false"})
      {:ok, 1} = CentralCatalog.set_margins(ctx.admin, [a.id], margins())
      assert CentralCatalog.use_default(ctx.admin, [a.id]) == {:error, :unavailable}

      default(ctx, "1000")
      assert CentralCatalog.use_default(ctx.admin, []) == {:error, :none_chosen}
      assert CentralCatalog.use_default(ctx.admin, [a.id, off.id]) == {:error, :unavailable}

      cashier = user_fixture()

      for user <- [cashier, %{cashier | role: "admin"}],
          do: assert(CentralCatalog.use_default(user, [a.id]) == {:error, :not_admin})

      assert [%{default_margin: false}] = selling()
    end

    test "leaves another organization's choices alone", ctx do
      central = central_product_fixture(ctx.operator)
      default(ctx, "1000")
      other = organization_fixture()
      {:ok, _} = CentralServices.set_source(ctx.operator, other.id, "central")
      :ok = CentralCatalog.set_selling(ctx.admin, central.id, false)

      in_org(other, fn ->
        assert [%{default_margin: true}] = selling()
        {:ok, theirs} = Accounts.set_user_role(user_fixture(store_id: nil), "admin")
        {:ok, 1} = CentralCatalog.set_margins(theirs, [central.id], margins())
      end)

      assert {:ok, 1} = CentralCatalog.use_default(ctx.admin, [central.id])
      in_org(other, fn -> assert [%{default_margin: false}] = selling() end)
      assert selling() == []
    end

    test "a product nobody used can still be deleted", ctx do
      central = central_product_fixture(ctx.operator)
      default(ctx, "1000")
      assert [_] = selling()
      assert {:ok, _} = CentralServices.delete_product(ctx.operator, central)
    end
  end
end
