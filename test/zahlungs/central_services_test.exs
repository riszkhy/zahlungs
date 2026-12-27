defmodule Zahlungs.CentralServicesTest do
  # Not async: the account and the products are the whole platform's.
  use Zahlungs.DataCase, async: false

  import Ecto.Query
  import Zahlungs.AccountsFixtures
  import Zahlungs.CentralServicesFixtures
  import Zahlungs.ServicesFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{Accounts, CentralServices}
  alias Zahlungs.Services.CentralCatalog
  alias Zahlungs.Services.Provider.Sbi.StubClient

  setup do
    clear_central_services()
    %{operator: superadmin_fixture()}
  end

  defp not_operators do
    cashier = user_fixture()
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    [cashier, admin, %{admin | role: "superadmin"}]
  end

  defp save(operator, credentials, provider \\ "sbi") do
    CentralServices.save_account(operator, %{
      "provider" => provider,
      "credentials" => credentials
    })
  end

  defp ok(data), do: {:ok, 200, %{"status" => "success", "code" => 200, "data" => data}}

  describe "the account" do
    test "is one, saved again in place, its secrets encrypted", %{operator: operator} do
      assert CentralServices.get_account(operator) == {:ok, nil}
      {:ok, _} = save(operator, credentials())
      {:ok, account} = save(operator, %{"member_id" => "M2"})

      assert [{1, stored}] =
               Repo.all(from a in "central_service_accounts", select: {a.id, a.credentials})

      for secret <- ["4711", "rahasia-uji"] do
        refute stored =~ secret
        refute inspect(account) =~ secret
      end

      assert CentralServices.public_values(account) == %{"member_id" => "M2"}
    end

    test "keeps what is stored for a blank field", %{operator: operator} do
      {:ok, _} = save(operator, credentials())

      {:ok, account} =
        save(operator, %{"member_id" => "M2", "pin" => "", "password" => " "})

      assert {:ok, _adapter, %{"member_id" => "M2", "pin" => "4711", "password" => "rahasia-uji"}} =
               CentralServices.connection(account)
    end

    test "starts empty with another provider", %{operator: operator} do
      {:ok, _} = save(operator, credentials())
      assert {:error, changeset} = save(operator, %{}, "fake")
      assert errors_on(changeset).credentials == ["lengkapi kredensial penyedia"]

      {:ok, fake} = save(operator, %{"secret" => "x1"}, "fake")
      assert {:ok, _, %{"secret" => "x1"} = kept} = CentralServices.connection(fake)
      assert map_size(kept) == 1
      assert {:error, _} = save(operator, %{"member_id" => "M1"})
    end

    test "needs a known provider and its credentials", %{operator: operator} do
      assert {:error, changeset} = save(operator, credentials(), "entah")
      assert errors_on(changeset).provider == ["pilih penyedia"]
      assert {:error, changeset} = save(operator, %{"member_id" => "M1"})
      assert errors_on(changeset).credentials == ["lengkapi kredensial penyedia"]
      assert CentralServices.get_account(operator) == {:ok, nil}
    end

    test "is the platform operator's only", %{operator: operator} do
      central_account_fixture(operator)

      for user <- not_operators() do
        assert CentralServices.get_account(user) == {:error, :not_platform_admin}
        assert save(user, credentials()) == {:error, :not_platform_admin}
      end
    end
  end

  describe "harga usaha" do
    test "is the cost plus the operator's margin, rounded up", %{operator: operator} do
      price = fn attrs ->
        operator |> central_product_fixture(attrs) |> CentralServices.business_price()
      end

      assert Decimal.equal?(price.(%{}), 10_400)

      assert Decimal.equal?(
               price.(%{"cost" => "11659", "margin_value" => "0", "price_rounding" => "100"}),
               11_700
             )

      # 2,5% of 10.150 is 253,75.
      assert Decimal.equal?(
               price.(%{"margin_type" => "percent", "margin_value" => "2.5"}),
               10_404
             )
    end

    test "of a bill is the provider's total plus the fee per month", %{operator: operator} do
      bill = central_bill_fixture(operator)
      total = Decimal.new(102_500)

      assert CentralServices.business_price(bill) == nil
      assert Decimal.equal?(CentralServices.business_bill_price(bill, total, 3), 104_000)

      rounded = %{bill | price_rounding: 1000}
      assert Decimal.equal?(CentralServices.business_bill_price(rounded, total, 1), 103_000)
      assert Decimal.equal?(CentralServices.business_bill_price(rounded, total, 3), 104_000)
    end
  end

  describe "products" do
    defp product_errors(operator, attrs) do
      base = %{
        "name" => "Pulsa Contoh",
        "category" => "pulsa",
        "provider_code" => "T10",
        "cost" => "10150",
        "margin_value" => "250"
      }

      {:error, changeset} = CentralServices.create_product(operator, Map.merge(base, attrs))
      errors_on(changeset)
    end

    test "need a code, a cost and a margin that isn't negative", %{operator: operator} do
      assert product_errors(operator, %{"provider_code" => " "}).provider_code == ["wajib diisi"]
      assert product_errors(operator, %{"name" => ""}).name == ["wajib diisi"]
      assert product_errors(operator, %{"cost" => "0"}).cost == ["harus lebih dari 0"]
      assert product_errors(operator, %{"cost" => "99999999999999"}).cost == ["terlalu besar"]

      assert product_errors(operator, %{"margin_value" => "-1"}).margin_value ==
               ["tidak boleh negatif"]

      assert product_errors(operator, %{"margin_type" => "percent", "margin_value" => "101"}).margin_value ==
               ["paling banyak 100%"]

      # Not read as 0, which would sell at cost.
      assert product_errors(operator, %{"margin_value" => " "}).margin_value == ["wajib diisi"]

      # The column keeps two; 0.004% would become 0.
      for value <- ["2.505", "0.004"] do
        assert product_errors(operator, %{"margin_type" => "percent", "margin_value" => value}).margin_value ==
                 ["paling banyak 2 angka di belakang koma"]
      end

      assert Map.has_key?(product_errors(operator, %{"category" => "entah"}), :category)
      assert Map.has_key?(product_errors(operator, %{"operator" => "entah"}), :operator)
      assert {:ok, []} = CentralServices.list_products(operator)
    end

    test "hold only what their category uses", %{operator: operator} do
      bill =
        central_bill_fixture(operator, %{
          "margin_type" => "percent",
          "operator" => "telkomsel",
          "provider_check_code" => "CEK",
          "ask_months" => "true"
        })

      assert %{margin_type: "amount", operator: nil, provider_check_code: nil, ask_months: true} =
               bill

      assert %{ask_months: false} = central_product_fixture(operator, %{"ask_months" => "true"})
    end

    test "have a code only once", %{operator: operator} do
      central_product_fixture(operator, %{"provider_code" => "T10"})

      assert product_errors(operator, %{"provider_code" => " T10 "}).provider_code ==
               ["sudah ada di daftar"]
    end

    test "are listed by name, filtered and searched literally", %{operator: operator} do
      central_product_fixture(operator, %{"name" => "Pulsa B", "provider_code" => "KODEB"})
      central_product_fixture(operator, %{"name" => "Diskon 5%", "provider_code" => "KODEA"})
      central_bill_fixture(operator, %{"name" => "Tagihan C"})

      names = fn opts ->
        {:ok, products} = CentralServices.list_products(operator, opts)
        Enum.map(products, & &1.name)
      end

      assert names.([]) == ["Diskon 5%", "Pulsa B", "Tagihan C"]
      assert names.(category: "tagihan") == ["Tagihan C"]
      assert names.(search: "%") == ["Diskon 5%"]
      assert names.(search: "kodeb") == ["Pulsa B"]
      assert names.(limit: 1, offset: 1) == ["Pulsa B"]
      assert CentralServices.count_products(operator, category: "pulsa") == {:ok, 2}
    end

    test "are changed and deleted, also when another tab was first", %{operator: operator} do
      product = central_product_fixture(operator)

      {:ok, changed} = CentralServices.update_product(operator, product, %{"active" => "false"})
      refute changed.active
      assert {:ok, %{active: false}} = CentralServices.get_product(operator, product.id)

      assert {:ok, _} = CentralServices.delete_product(operator, product)
      assert {:ok, _} = CentralServices.delete_product(operator, product)
      assert CentralServices.get_product(operator, product.id) == {:error, :not_found}

      assert {:error, changeset} =
               CentralServices.update_product(operator, product, %{"name" => "Baru"})

      assert errors_on(changeset).name == ["produk ini sudah dihapus"]
    end

    test "stay a bill, or not one, once an organization has priced them", ctx do
      %{operator: operator} = ctx
      pulsa = central_product_fixture(operator)
      bill = central_bill_fixture(operator)
      to_bill = %{"category" => "tagihan"}

      # Nobody sells it yet: anything goes.
      {:ok, changed} = CentralServices.update_product(operator, pulsa, to_bill)

      {:ok, pulsa} =
        CentralServices.update_product(operator, changed, %{
          "category" => "pulsa",
          "cost" => "10150"
        })

      {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
      {:ok, _} = CentralServices.set_source(with_account(operator), default_org().id, "central")

      margins = %{
        "margin_type" => "amount",
        "margin_value" => "1500",
        "bill_fee" => "1500",
        "price_rounding" => "0"
      }

      {:ok, 2} = CentralCatalog.set_margins(admin, [pulsa.id, bill.id], margins)

      for {product, category} <- [{pulsa, "tagihan"}, {bill, "pulsa"}] do
        attrs = %{"category" => category, "cost" => "10150"}
        assert {:error, changeset} = CentralServices.update_product(operator, product, attrs)
        assert [message] = errors_on(changeset).category
        assert message =~ "Buat produk baru"
        {:ok, same} = CentralServices.get_product(operator, product.id)
        assert same.category == product.category
      end

      data = %{"category" => "paket_data", "name" => "Data Contoh"}

      assert {:ok, %{category: "paket_data"}} =
               CentralServices.update_product(operator, pulsa, data)
    end

    defp with_account(operator) do
      central_account_fixture(operator)
      operator
    end

    test "forget what SBI said about another code", %{operator: operator} do
      product = central_product_fixture(operator)
      Repo.update_all("central_service_products", set: [provider_status: "gangguan"])
      {:ok, product} = CentralServices.get_product(operator, product.id)

      {:ok, same} = CentralServices.update_product(operator, product, %{"name" => "Baru"})
      assert same.provider_status == "gangguan"
      {:ok, other} = CentralServices.update_product(operator, same, %{"provider_code" => "LAIN"})
      assert other.provider_status == nil
    end

    test "take the typed products of their code along, in every organization", ctx do
      [a, b] = orgs = [organization_fixture(), organization_fixture()]

      typed =
        for org <- orgs, code <- ["N1", "N2", "N3"] do
          in_org(org, fn -> service_product_fixture(%{provider_code: code}).id end)
        end

      [a1, a2, a3, b1, b2, b3] = typed

      # Added.
      product = central_product_fixture(ctx.operator, %{"provider_code" => "n1"})
      assert {linked(a), linked(b)} == {[a1], [b1]}

      assert {:error, _} =
               CentralServices.create_product(ctx.operator, %{
                 "name" => "",
                 "category" => "pulsa",
                 "provider_code" => "N2"
               })

      # Turned on.
      off = central_product_fixture(ctx.operator, %{"provider_code" => "N2", "active" => "false"})
      assert {linked(a), linked(b)} == {[a1], [b1]}
      {:ok, _} = CentralServices.update_product(ctx.operator, off, %{"active" => "true"})
      assert {linked(a), linked(b)} == {[a1, a2], [b1, b2]}

      # Given another code: what followed it still does, so N3's own goes.
      changes = %{"provider_code" => "N3", "name" => ""}
      assert {:error, _} = CentralServices.update_product(ctx.operator, product, changes)
      assert {linked(a), linked(b)} == {[a1, a2], [b1, b2]}

      {:ok, _} =
        CentralServices.update_product(ctx.operator, product, %{changes | "name" => "Baru"})

      assert {linked(a), linked(b)} == {[a1, a2], [b1, b2]}
      assert Repo.get!(Zahlungs.Services.Product, a3, skip_org_id: true).deleted_at
      assert Repo.get!(Zahlungs.Services.Product, b3, skip_org_id: true).deleted_at
    end

    test "saved from an old form, are linked as they are now", %{operator: operator} do
      old_form = central_product_fixture(operator, %{"provider_code" => "N9"})
      {:ok, _} = CentralServices.update_product(operator, old_form, %{"active" => "false"})
      org = organization_fixture()
      in_org(org, fn -> service_product_fixture(%{provider_code: "N9"}) end)

      assert {:ok, %{name: "Baru"}} =
               CentralServices.update_product(operator, old_form, %{"name" => "Baru"})

      assert {:ok, %{active: false}} = CentralServices.get_product(operator, old_form.id)
      assert linked(org) == []
    end

    test "are the platform operator's only", %{operator: operator} do
      product = central_product_fixture(operator)

      for user <- not_operators() do
        for result <- [
              CentralServices.list_products(user),
              CentralServices.count_products(user),
              CentralServices.get_product(user, product.id),
              CentralServices.create_product(user, %{}),
              CentralServices.update_product(user, product, %{"name" => "Baru"}),
              CentralServices.delete_product(user, product),
              CentralServices.search_catalog(user, "pln")
            ],
            do: assert(result == {:error, :not_platform_admin})
      end

      assert {:ok, [_]} = CentralServices.list_products(operator)
    end

    test "can be looked up at SBI without an account", %{operator: operator} do
      StubClient.expect("pricelist", {:ok, 200, pricelist()})

      assert {:ok, [%{code: "T10", name: "THREE 10.000"}]} =
               CentralServices.search_catalog(operator, "three")

      StubClient.expect("pricelist", {:error, :timeout})
      assert CentralServices.search_catalog(operator, "three") == {:error, :unavailable}
    end
  end

  describe "prices from SBI" do
    setup %{operator: operator} do
      central_account_fixture(operator)
      :ok
    end

    test "are shown for what changed, saving nothing", %{operator: operator} do
      up = central_product_fixture(operator, %{"provider_code" => "UP"})
      central_product_fixture(operator, %{"provider_code" => "SAME"})
      central_product_fixture(operator, %{"provider_code" => "SILENT"})
      bill = central_bill_fixture(operator, %{"provider_code" => "BILL"})
      free = central_product_fixture(operator, %{"provider_code" => "ZERO"})
      {:ok, before} = CentralServices.list_products(operator)

      sbi_prices(%{
        "UP" => 10_300,
        "SAME" => 10_150,
        "BILL" => {99_000, "gangguan"},
        "ZERO" => {0, "kosong"}
      })

      assert {:ok, %{rows: rows, unanswered: 1}} = CentralServices.price_update(operator)
      rows = Map.new(rows, &{&1.product.id, &1})
      assert rows |> Map.keys() |> Enum.sort() == Enum.sort([up.id, bill.id, free.id])

      assert Decimal.equal?(rows[up.id].new_cost, 10_300)
      assert Decimal.equal?(rows[up.id].old_price, 10_400)
      assert Decimal.equal?(rows[up.id].new_price, 10_550)
      assert %{status: "gangguan", new_price: nil} = rows[bill.id]
      assert Decimal.equal?(rows[bill.id].new_cost, 2500)
      # A price of 0 is no price.
      assert %{status: "kosong"} = rows[free.id]
      assert Decimal.equal?(rows[free.id].new_cost, 10_150)

      assert CentralServices.list_products(operator) == {:ok, before}
    end

    test "are saved without touching what changed since", %{operator: operator} do
      kept = central_product_fixture(operator, %{"provider_code" => "A"})
      gone = central_product_fixture(operator, %{"provider_code" => "B"})
      other = central_product_fixture(operator, %{"provider_code" => "C"})
      sbi_prices(%{"A" => {10_300, "gangguan"}, "B" => 10_300, "C" => 10_300})
      {:ok, %{rows: rows}} = CentralServices.price_update(operator)

      {:ok, _} = CentralServices.update_product(operator, kept, %{"margin_value" => "700"})
      {:ok, _} = CentralServices.delete_product(operator, gone)
      {:ok, _} = CentralServices.update_product(operator, other, %{"provider_code" => "D"})

      assert CentralServices.apply_price_update(operator, rows) == {:ok, 1}

      {:ok, kept} = CentralServices.get_product(operator, kept.id)
      assert Decimal.equal?(kept.cost, 10_300)
      assert Decimal.equal?(kept.margin_value, 700)
      assert kept.provider_status == "gangguan"
      assert kept.provider_checked_at
      {:ok, other} = CentralServices.get_product(operator, other.id)
      assert Decimal.equal?(other.cost, 10_150)
    end

    test "are not there when SBI doesn't answer", %{operator: operator} do
      assert CentralServices.price_update(operator) == {:ok, %{rows: [], unanswered: 0}}
      central_product_fixture(operator)
      sbi_prices(%{})
      assert CentralServices.price_update(operator) == {:error, :unavailable}

      clear_central_services()
      assert CentralServices.price_update(operator) == {:error, :no_account}
    end

    test "are the platform operator's only" do
      for user <- not_operators() do
        assert CentralServices.price_update(user) == {:error, :not_platform_admin}
        assert CentralServices.apply_price_update(user, []) == {:error, :not_platform_admin}
      end
    end
  end

  describe "copying from an organization" do
    @margins %{
      "margin_type" => "amount",
      "margin_value" => "300",
      "price_rounding" => "500",
      "bill_fee" => "700"
    }

    defp copyable(operator, org) do
      {:ok, copyable} = CentralServices.copyable(operator, org.id)
      copyable
    end

    defp org_with_products do
      org = organization_fixture()

      products =
        in_org(org, fn ->
          deposit_account_fixture()

          %{
            pulsa:
              service_product_fixture(%{
                name: "Pulsa A",
                operator: "telkomsel",
                provider_code: "A10",
                active: false
              }),
            token:
              service_product_fixture(%{
                name: "Token B",
                category: "token_pln",
                provider_code: "B20",
                owner_check: false,
                margin_type: "percent",
                margin_value: "5"
              }),
            bill:
              service_product_fixture(%{
                name: "Tagihan C",
                category: "tagihan",
                provider_code: "CPLN",
                cost: "2500",
                ask_months: true,
                margin_type: "percent",
                margin_value: "2"
              })
          }
        end)

      {org, products}
    end

    defp linked(org) do
      in_org(org, fn ->
        Repo.all(
          from p in Zahlungs.Services.Product,
            where: not is_nil(p.central_product_id) and is_nil(p.deleted_at),
            order_by: p.id,
            select: p.id
        )
      end)
    end

    defp ids(products), do: products |> Map.values() |> Enum.map(& &1.id)

    test "offers what has a code and isn't there yet", %{operator: operator} do
      {org, %{pulsa: pulsa, token: token, bill: bill}} = org_with_products()
      # Off, so the typed one doesn't follow it.
      central_product_fixture(operator, %{"provider_code" => "b20", "active" => "false"})

      in_org(org, fn ->
        service_product_fixture(%{name: "Tanpa kode"})
        service_product_fixture(%{name: "Pulsa Z", provider_code: "a10 "})
        gone = service_product_fixture(%{name: "Lama", provider_code: "OLD"})
        delete_service_product(gone)
      end)

      in_org(organization_fixture(), fn -> service_product_fixture(%{provider_code: "X1"}) end)

      copyable = copyable(operator, org)
      assert Enum.map(copyable.products, & &1.id) == [pulsa.id, bill.id]
      refute token.id in Enum.map(copyable.products, & &1.id)
      assert %{without_code: 1, already: 1, repeated: 1} = copyable
      assert copyable.organization.id == org.id
      assert CentralServices.copyable(operator, 0) == {:error, :not_found}
    end

    test "takes the products with the operator's margins", %{operator: operator} do
      {org, products} = org_with_products()
      assert CentralServices.copy(operator, org.id, ids(products), @margins) == {:ok, 3}

      {:ok, [pulsa, bill, token]} = CentralServices.list_products(operator)

      assert %{name: "Pulsa A", operator: "telkomsel", provider_code: "A10", active: false} =
               pulsa

      assert Decimal.equal?(pulsa.cost, 10_150)
      assert Decimal.equal?(CentralServices.business_price(pulsa), 10_500)
      assert %{category: "token_pln", owner_check: false, margin_type: "amount"} = token
      assert Decimal.equal?(token.margin_value, 300)
      assert %{category: "tagihan", ask_months: true, margin_type: "amount"} = bill
      assert Decimal.equal?(bill.cost, 2500)
      assert Decimal.equal?(bill.margin_value, 700)
    end

    test "the organization's products follow the copies, at their own prices",
         %{operator: operator} do
      {org, products} = org_with_products()

      prices = fn ->
        in_org(org, fn ->
          for product <- Zahlungs.Services.list_products(), into: %{} do
            {:ok, %{price: price}} = Zahlungs.Services.price_for(product, 100_000)
            {product.id, {product.name, Decimal.to_string(price, :normal)}}
          end
        end)
      end

      before = prices.()
      assert CentralServices.copy(operator, org.id, ids(products), @margins) == {:ok, 3}
      assert prices.() == before
      assert linked(org) == Enum.sort([products.token.id, products.bill.id])
      # Off sale there, so off here: linked once the operator turns it on.
      assert %{products: [], already: 1} = copyable(operator, org)

      {:ok, [pulsa | _]} = CentralServices.list_products(operator)
      {:ok, _} = CentralServices.update_product(operator, pulsa, %{"active" => "true"})
      assert linked(org) == Enum.sort(ids(products))
      assert prices.() == before
      assert %{products: [], already: 0} = copyable(operator, org)
    end

    test "is all or nothing", %{operator: operator} do
      {org, products} = org_with_products()
      {other, foreign} = org_with_products()
      all = ids(products)
      copy = fn ids, margins -> CentralServices.copy(operator, org.id, ids, margins) end

      assert copy.([], @margins) == {:error, :none_chosen}
      assert copy.([foreign.pulsa.id | all], @margins) == {:error, :changed}
      assert {:error, %Ecto.Changeset{}} = copy.(all, %{@margins | "margin_value" => "-1"})
      # The bill comes after a product that was already written.
      assert {:error, changeset} = copy.(all, %{@margins | "bill_fee" => ""})
      assert errors_on(changeset).margin_value == ["wajib diisi"]
      assert CentralServices.list_products(operator) == {:ok, []}

      # Another tab was first with one of them.
      central_product_fixture(operator, %{"provider_code" => "CPLN"})
      assert copy.(all, @margins) == {:error, :changed}
      assert CentralServices.count_products(operator) == {:ok, 1}

      # Without bills their fee isn't needed.
      assert copy.([products.pulsa.id], %{@margins | "bill_fee" => ""}) == {:ok, 1}
      assert %{already: 2} = copyable(operator, other)
    end

    test "is the platform operator's only" do
      {org, products} = org_with_products()

      for user <- not_operators() do
        assert CentralServices.copyable(user, org.id) == {:error, :not_platform_admin}

        assert CentralServices.copy(user, org.id, ids(products), @margins) ==
                 {:error, :not_platform_admin}
      end
    end
  end

  describe "the default margin" do
    test "is not set at first, then set, changed and unset", %{operator: operator} do
      central_account_fixture(operator)
      assert CentralServices.default_margin() == nil

      for amount <- ["1000", "0", "100000"] do
        assert {:ok, _} = CentralServices.set_default_margin(operator, amount)
        assert Decimal.equal?(CentralServices.default_margin(), amount)
      end

      for blank <- ["", nil] do
        {:ok, _} = CentralServices.set_default_margin(operator, "1000")
        assert {:ok, _} = CentralServices.set_default_margin(operator, blank)
        assert CentralServices.default_margin() == nil
      end
    end

    test "is whole rupiah from 0 to 100.000", %{operator: operator} do
      central_account_fixture(operator)
      {:ok, _} = CentralServices.set_default_margin(operator, "1000")

      for wrong <- ["-1", "100001", "10.5", "abc"] do
        assert {:error, %Ecto.Changeset{errors: [{:default_margin, _}]}} =
                 CentralServices.set_default_margin(operator, wrong)
      end

      assert Decimal.equal?(CentralServices.default_margin(), 1000)
    end

    test "needs the operator and the operator's account", %{operator: operator} do
      assert CentralServices.default_margin() == nil
      assert CentralServices.set_default_margin(operator, "1000") == {:error, :no_account}

      for user <- not_operators() do
        assert CentralServices.set_default_margin(user, "1000") == {:error, :not_platform_admin}
        assert CentralServices.count_organizations(user) == {:error, :not_platform_admin}
      end
    end

    test "stays when the account is saved again", %{operator: operator} do
      central_account_fixture(operator)
      {:ok, _} = CentralServices.set_default_margin(operator, "1000")
      central_account_fixture(operator)
      assert Decimal.equal?(CentralServices.default_margin(), 1000)
    end

    test "counts the active organizations it is for", %{operator: operator} do
      central_account_fixture(operator)
      {:ok, before} = CentralServices.count_organizations(operator)
      org = default_org()
      {:ok, _} = CentralServices.set_source(operator, org.id, "central")
      assert CentralServices.count_organizations(operator) == {:ok, before + 1}

      Repo.update_all(from(o in "organizations", where: o.id == ^org.id),
        set: [status: "suspended"]
      )

      assert CentralServices.count_organizations(operator) == {:ok, before}
    end
  end
end
