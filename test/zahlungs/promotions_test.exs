defmodule Zahlungs.PromotionsTest do
  @moduledoc """
  Promotions: percent or rupiah discounts on products or categories, for a
  date range, in all stores or chosen ones. One per sale line, the largest;
  consignment products never get one.
  """
  use Zahlungs.DataCase, async: true

  import Zahlungs.AccountsFixtures
  import Zahlungs.CatalogFixtures
  import Zahlungs.PromotionsFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{Accounts, LocalTime, Promotions}
  alias Zahlungs.Promotions.Promotion

  defp d(value), do: Decimal.new(value)

  defp admin do
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    admin
  end

  defp today, do: LocalTime.today(default_store())

  defp attrs(extra) do
    Map.merge(
      %{
        "name" => "Promo #{System.unique_integer([:positive])}",
        "kind" => "percent",
        "value" => "10",
        "starts_on" => Date.to_iso8601(today()),
        "ends_on" => Date.to_iso8601(Date.add(today(), 7))
      },
      extra
    )
  end

  defp buy_get_attrs(extra) do
    attrs(Map.merge(%{"kind" => "buy_get", "buy_quantity" => "2", "free_quantity" => "1"}, extra))
  end

  defp spend_attrs(extra) do
    %{"kind" => "spend_amount", "value" => "10000", "min_spend" => "100000"}
    |> Map.merge(extra)
    |> attrs()
  end

  describe "promotions" do
    test "an admin creates one on products and categories" do
      product = product_fixture()
      category = category_fixture()

      assert {:ok, promotion} =
               Promotions.create_promotion(
                 admin(),
                 attrs(%{
                   "product_ids" => [to_string(product.id)],
                   "category_ids" => [to_string(category.id)]
                 })
               )

      promotion = Promotions.get_promotion!(promotion.id)
      assert promotion.product_ids == [product.id]
      assert promotion.category_ids == [category.id]
      assert promotion.all_stores
    end

    test "only an admin manages promotions" do
      product = product_fixture()

      assert Promotions.create_promotion(user_fixture(), attrs(%{"product_ids" => [product.id]})) ==
               {:error, :unauthorized}

      promotion = promotion_fixture()

      assert Promotions.update_promotion(user_fixture(), promotion, %{"name" => "x"}) ==
               {:error, :unauthorized}

      assert Promotions.set_active(user_fixture(), promotion, false) == {:error, :unauthorized}
    end

    test "invalid promotions are refused" do
      product = product_fixture()
      admin = admin()

      assert {:error, cs} =
               Promotions.create_promotion(
                 admin,
                 attrs(%{"value" => "101", "product_ids" => [product.id]})
               )

      assert errors_on(cs)[:value]

      assert {:error, cs} =
               Promotions.create_promotion(
                 admin,
                 attrs(%{
                   "ends_on" => Date.to_iso8601(Date.add(today(), -1)),
                   "product_ids" => [product.id]
                 })
               )

      assert errors_on(cs)[:ends_on]

      assert {:error, cs} = Promotions.create_promotion(admin, attrs(%{}))
      assert errors_on(cs)[:product_ids]

      assert {:error, cs} =
               Promotions.create_promotion(
                 admin,
                 attrs(%{"all_stores" => "false", "product_ids" => [product.id]})
               )

      assert errors_on(cs)[:store_ids]
    end

    test "a promotion can't lose its name" do
      promotion = promotion_fixture()

      for name <- ["", "   ", nil] do
        assert {:error, cs} = Promotions.update_promotion(admin(), promotion, %{"name" => name})
        assert errors_on(cs)[:name]
      end
    end

    test "another organization's product can't be a target" do
      # The default organization first, so the product below is the other's.
      admin = admin()

      theirs =
        in_org(organization_fixture(), fn ->
          {:ok, product} =
            Zahlungs.Catalog.create_product(Zahlungs.Scope.for_store(store_fixture()), %{
              name: "Asing",
              sku: unique_sku(),
              price: Decimal.new("1000"),
              stock: 1
            })

          product
        end)

      name = "Asing #{System.unique_integer([:positive])}"

      assert {:error, cs} =
               Promotions.create_promotion(
                 admin,
                 attrs(%{"name" => name, "product_ids" => [theirs.id]})
               )

      assert errors_on(cs)[:product_ids]
      refute Enum.any?(Promotions.list_promotions(), &(&1.promotion.name == name))
    end

    test "an update replaces the targets and the stores" do
      promotion = promotion_fixture()
      other = product_fixture()
      store = default_store()

      assert {:ok, _} =
               Promotions.update_promotion(admin(), promotion, %{
                 "product_ids" => [other.id],
                 "all_stores" => "false",
                 "store_ids" => [to_string(store.id)]
               })

      promotion = Promotions.get_promotion!(promotion.id)
      assert promotion.product_ids == [other.id]
      assert promotion.store_ids == [store.id]
      refute promotion.all_stores
    end

    test "an admin creates a buy X get Y one" do
      product = product_fixture()

      for value <- [nil, "", "abc", "500"] do
        assert {:ok, promotion} =
                 Promotions.create_promotion(
                   admin(),
                   buy_get_attrs(%{"value" => value, "product_ids" => [product.id]})
                 )

        promotion = Promotions.get_promotion!(promotion.id)

        assert {promotion.kind, promotion.buy_quantity, promotion.free_quantity} ==
                 {"buy_get", 2, 1}

        assert Decimal.equal?(promotion.value, 0)
        assert Promotion.offer(promotion) == "Beli 2 gratis 1"
      end
    end

    test "a buy X get Y one needs 1 to 99, and no more free than bought" do
      product = product_fixture()
      admin = admin()

      save = fn buy, free ->
        Promotions.create_promotion(
          admin,
          buy_get_attrs(%{
            "buy_quantity" => buy,
            "free_quantity" => free,
            "product_ids" => [product.id]
          })
        )
      end

      for buy <- ["", "0", "100", "1.5", "-1"] do
        assert {:error, cs} = save.(buy, "1")
        assert errors_on(cs)[:buy_quantity], "buy #{inspect(buy)} was accepted"
      end

      for free <- ["", "0", "-1"] do
        assert {:error, cs} = save.("2", free)
        assert errors_on(cs)[:free_quantity], "free #{inspect(free)} was accepted"
      end

      assert {:error, cs} = save.("2", "3")
      assert errors_on(cs)[:free_quantity] == ["tidak boleh lebih banyak dari jumlah beli"]

      assert {:ok, _} = save.("1", "1")
      assert {:ok, _} = save.("99", "99")
    end

    test "only a buy X get Y one keeps the two quantities" do
      promotion = buy_get_fixture(2, 1)

      assert {:ok, _} =
               Promotions.update_promotion(admin(), promotion, %{
                 "kind" => "percent",
                 "value" => "10",
                 "buy_quantity" => "2",
                 "free_quantity" => "1"
               })

      promotion = Promotions.get_promotion!(promotion.id)
      assert {promotion.buy_quantity, promotion.free_quantity} == {nil, nil}
      assert Decimal.equal?(promotion.value, 10)

      # Without a value of its own it can't become a percent one again.
      assert {:error, cs} =
               Promotions.update_promotion(admin(), buy_get_fixture(2, 1), %{"kind" => "percent"})

      assert errors_on(cs)[:value]

      assert {:ok, percent} =
               Promotions.create_promotion(
                 admin(),
                 attrs(%{"buy_quantity" => "2", "product_ids" => [product_fixture().id]})
               )

      assert Promotions.get_promotion!(percent.id).buy_quantity == nil
    end

    test "a rupiah value isn't kept as a percentage" do
      promotion = promotion_fixture(%{kind: "amount", value: "5000"})

      assert {:error, cs} =
               Promotions.update_promotion(admin(), promotion, %{
                 "kind" => "percent",
                 "value" => "5000"
               })

      assert errors_on(cs)[:value]
    end

    test "turning a buy X get Y one off and on keeps its quantities" do
      promotion = buy_get_fixture(2, 1)

      assert {:ok, _} = Promotions.set_active(admin(), promotion, false)
      assert {:ok, _} = Promotions.set_active(admin(), promotion, true)

      promotion = Promotions.get_promotion!(promotion.id)
      assert promotion.active
      assert {promotion.buy_quantity, promotion.free_quantity} == {2, 1}
    end

    test "an admin creates one on a minimum spend, for everything in the shop" do
      product = product_fixture()

      for extra <- [%{}, %{"product_ids" => [product.id], "buy_quantity" => "2"}] do
        assert {:ok, saved} = Promotions.create_promotion(admin(), spend_attrs(extra))

        promotion = Promotions.get_promotion!(saved.id)
        assert {promotion.kind, promotion.targets} == {"spend_amount", []}
        assert Decimal.equal?(promotion.min_spend, 100_000)
        assert Decimal.equal?(promotion.value, 10_000)
        assert {promotion.max_discount, promotion.buy_quantity} == {nil, nil}
        assert Promotion.offer(promotion) == "Belanja Rp 100.000 potong Rp 10.000"
      end
    end

    test "a percent of the spend may have a most it takes off" do
      percent = %{"kind" => "spend_percent", "value" => "10"}

      for {most, offer} <- [
            {"20000", "Belanja Rp 100.000 potong 10% (maks. Rp 20.000)"},
            {"", "Belanja Rp 100.000 potong 10%"}
          ] do
        assert {:ok, saved} =
                 Promotions.create_promotion(
                   admin(),
                   percent |> Map.put("max_discount", most) |> spend_attrs()
                 )

        assert Promotion.offer(Promotions.get_promotion!(saved.id)) == offer
      end

      assert Promotion.offer(spend_fixture("100000", "2.5%")) == "Belanja Rp 100.000 potong 2,5%"

      # Only a percent has one.
      assert {:ok, amount} =
               Promotions.create_promotion(admin(), spend_attrs(%{"max_discount" => "20000"}))

      assert Promotions.get_promotion!(amount.id).max_discount == nil
    end

    test "a minimum spend and what it takes off are checked" do
      admin = admin()
      percent = %{"kind" => "spend_percent", "value" => "10"}

      refused = fn field, extra ->
        assert {:error, cs} = Promotions.create_promotion(admin, spend_attrs(extra))
        errors = errors_on(cs)
        assert Map.keys(errors) == [field], "#{inspect(extra)}: #{inspect(errors)}"
        hd(errors[field])
      end

      for spend <- ["", "0", "-1", "1000000001"],
          do: refused.(:min_spend, Map.put(percent, "min_spend", spend))

      assert refused.(:min_spend, %{"min_spend" => "100000.50"}) == "harus rupiah penuh"

      for value <- ["100000", "150000"],
          do:
            assert(
              refused.(:value, %{"value" => value}) == "harus lebih kecil dari minimal belanja"
            )

      for value <- ["", "0", "-5"], do: refused.(:value, %{"value" => value})
      assert refused.(:value, %{"value" => "10000.50"}) == "harus rupiah penuh"

      for value <- ["0", "101"], do: refused.(:value, Map.put(percent, "value", value))

      for most <- ["0", "-1", "0.50", "1000000001", "99999999999999"],
          do: refused.(:max_discount, Map.put(percent, "max_discount", most))

      assert {:ok, _} =
               Promotions.create_promotion(admin, spend_attrs(%{"min_spend" => "1000000000"}))
    end

    # A version of the app that doesn't know the kind would take it off each of
    # its products.
    test "a product promotion that asks for a minimum spend loses its products" do
      category = category_fixture()
      promotion = promotion_fixture(%{category_ids: [category.id]})
      terms = %{"kind" => "spend_amount", "value" => "10000", "min_spend" => "100000"}

      assert {:ok, _} = Promotions.update_promotion(admin(), promotion, terms)
      promotion = Promotions.get_promotion!(promotion.id)
      assert {promotion.kind, promotion.targets} == {"spend_amount", []}

      percent = %{"kind" => "percent", "value" => "10"}
      assert {:error, cs} = Promotions.update_promotion(admin(), promotion, percent)
      assert errors_on(cs)[:product_ids]

      product = product_fixture()
      percent = Map.merge(percent, %{"product_ids" => [product.id], "min_spend" => "5000"})
      assert {:ok, _} = Promotions.update_promotion(admin(), promotion, percent)

      promotion = Promotions.get_promotion!(promotion.id)
      assert {promotion.min_spend, promotion.max_discount} == {nil, nil}
      assert promotion.product_ids == [product.id]
    end

    test "rupiah off a spend isn't kept as a percentage" do
      promotion = spend_fixture("100000", "10000")

      assert {:error, cs} =
               Promotions.update_promotion(admin(), promotion, %{"kind" => "spend_percent"})

      assert errors_on(cs)[:value]
    end

    test "the list says which promotions run, are coming, ended or are off" do
      t = LocalTime.today(nil)
      running = promotion_fixture(%{starts_on: t, ends_on: t})
      coming = promotion_fixture(%{starts_on: Date.add(t, 1), ends_on: Date.add(t, 2)})
      ended = promotion_fixture(%{starts_on: Date.add(t, -3), ends_on: Date.add(t, -1)})
      off = promotion_fixture(%{starts_on: t, ends_on: t, active: false})

      status = Map.new(Promotions.list_promotions(), &{&1.promotion.id, &1.status})

      assert status[running.id] == :running
      assert status[coming.id] == :scheduled
      assert status[ended.id] == :ended
      assert status[off.id] == :inactive
    end

    test "the limit on a cashier's manual discount" do
      admin = admin()
      org_id = admin.organization_id

      assert Promotions.cashier_discount_limit(org_id) == nil
      assert {:ok, _} = Promotions.set_cashier_discount_limit(admin, "10")
      assert Decimal.equal?(Promotions.cashier_discount_limit(org_id), d("10"))
      assert Promotions.set_cashier_discount_limit(user_fixture(), "5") == {:error, :unauthorized}
      assert {:error, %Ecto.Changeset{}} = Promotions.set_cashier_discount_limit(admin, "101")
      assert {:ok, _} = Promotions.set_cashier_discount_limit(admin, "")
      assert Promotions.cashier_discount_limit(org_id) == nil
    end
  end

  describe "engine" do
    alias Zahlungs.Promotions.PromotionTarget

    defp promo(id, kind, value, targets) do
      %Promotion{
        id: id,
        name: "P#{id}",
        kind: kind,
        value: d(value),
        targets:
          Enum.map(targets, fn {field, target} -> struct(PromotionTarget, [{field, target}]) end)
      }
    end

    defp line(price, qty, product \\ %{id: 1, category_id: 9, consignment: false}),
      do: %{product: product, quantity: qty, unit_price: d(price)}

    defp discount_of(lines, promos), do: lines |> Promotions.apply(promos) |> hd()

    test "percent is floored to the rupiah" do
      assert Decimal.equal?(
               discount_of([line("12350", 1)], [promo(1, "percent", "10", product_id: 1)]).discount,
               d("1235")
             )

      assert Decimal.equal?(
               discount_of([line("12355", 1)], [promo(1, "percent", "10", product_id: 1)]).discount,
               d("1235")
             )
    end

    test "rupiah is per unit and never more than the line" do
      assert Decimal.equal?(
               discount_of([line("10000", 3)], [promo(1, "amount", "2000", product_id: 1)]).discount,
               d("6000")
             )

      assert Decimal.equal?(
               discount_of([line("3000", 1)], [promo(1, "amount", "5000", product_id: 1)]).discount,
               d("3000")
             )
    end

    test "the largest discount wins, a tie goes to the older promotion" do
      promos = [
        promo(1, "percent", "5", product_id: 1),
        promo(2, "amount", "1000", category_id: 9)
      ]

      result = discount_of([line("10000", 1)], promos)

      assert Decimal.equal?(result.discount, d("1000"))
      assert {result.promotion_id, result.promotion_name} == {2, "P2"}

      tie = [promo(7, "amount", "500", product_id: 1), promo(3, "amount", "500", category_id: 9)]
      assert discount_of([line("10000", 1)], tie).promotion_id == 3
    end

    test "consignment products and lines without a promotion get nothing" do
      consigned = line("10000", 1, %{id: 1, category_id: 9, consignment: true})
      result = discount_of([consigned], [promo(1, "percent", "10", product_id: 1)])

      assert {Decimal.to_integer(result.discount), result.promotion_id, result.promotion_name} ==
               {0, nil, nil}

      other = line("10000", 1, %{id: 2, category_id: 8, consignment: false})
      assert discount_of([other], [promo(1, "percent", "10", product_id: 1)]).promotion_id == nil
    end

    test "active_for: the first and last day count, in the store's local date" do
      store = default_store()
      t = today()
      product = product_fixture()
      ids = [product.id]

      today_only = promotion_fixture(%{product_ids: ids, starts_on: t, ends_on: t})

      ended =
        promotion_fixture(%{
          product_ids: ids,
          starts_on: Date.add(t, -5),
          ends_on: Date.add(t, -1)
        })

      coming =
        promotion_fixture(%{product_ids: ids, starts_on: Date.add(t, 1), ends_on: Date.add(t, 5)})

      off = promotion_fixture(%{product_ids: ids, starts_on: t, ends_on: t, active: false})

      elsewhere =
        promotion_fixture(%{
          product_ids: ids,
          starts_on: t,
          ends_on: t,
          all_stores: false,
          store_ids: [store_fixture().id]
        })

      here =
        promotion_fixture(%{
          product_ids: ids,
          starts_on: t,
          ends_on: t,
          all_stores: false,
          store_ids: [store.id]
        })

      found = store |> Promotions.active_for(t) |> Enum.map(& &1.id)

      assert today_only.id in found
      assert here.id in found
      refute Enum.any?([ended.id, coming.id, off.id, elsewhere.id], &(&1 in found))

      assert [%Promotion{targets: [%PromotionTarget{product_id: product_id}]} | _] =
               Promotions.active_for(store, t)

      assert product_id == product.id
    end

    test "active_for: another organization's promotions are not seen" do
      promotion = promotion_fixture()

      in_org(organization_fixture(), fn ->
        refute promotion.id in Enum.map(Promotions.active_for(nil, today()), & &1.id)
      end)
    end
  end

  describe "sales" do
    import Zahlungs.ShiftsFixtures

    alias Zahlungs.{Customers, Sales}

    setup do
      user = user_on_shift_fixture()
      product = product_fixture(price: Decimal.new("10000"), stock: 20)
      promotion = promotion_fixture(%{product_ids: [product.id]})
      %{user: user, product: product, promotion: promotion}
    end

    defp sell(user, product, qty, payment \\ %{}) do
      Sales.create_sale(
        user,
        [%{product_id: product.id, quantity: qty}],
        Map.merge(%{amount_paid: "1000000"}, payment)
      )
    end

    test "a sale takes each line's promotion off and keeps it on the line", ctx do
      assert {:ok, sale} = sell(ctx.user, ctx.product, 2)
      assert [item] = sale.items

      assert Decimal.equal?(item.discount, d("2000"))
      assert Decimal.equal?(item.line_total, d("18000"))
      assert Decimal.equal?(item.unit_price, d("10000"))
      assert {item.promotion_id, item.promotion_name} == {ctx.promotion.id, ctx.promotion.name}
      assert Decimal.equal?(sale.subtotal, d("18000"))
      assert Decimal.equal?(sale.total, d("18000"))
    end

    test "the sale works the promotion out itself", ctx do
      {:ok, _} = Promotions.set_active(promo_admin(), ctx.promotion, false)

      assert {:ok, %{items: [item]}} = sell(ctx.user, ctx.product, 2)
      assert Decimal.equal?(item.discount, d("0"))
      assert item.promotion_id == nil
    end

    test "another store's promotion and consignment products get nothing", ctx do
      {:ok, _} =
        Promotions.update_promotion(promo_admin(), ctx.promotion, %{
          all_stores: false,
          store_ids: [store_fixture().id]
        })

      assert {:ok, %{items: [item]}} = sell(ctx.user, ctx.product, 1)
      assert Decimal.equal?(item.discount, d("0"))

      consigned =
        product_fixture(
          price: Decimal.new("10000"),
          consignment: true,
          supplier_id: supplier_fixture().id
        )

      promotion_fixture(%{product_ids: [consigned.id]})
      assert {:ok, %{items: [item]}} = sell(ctx.user, consigned, 1)
      assert Decimal.equal?(item.discount, d("0"))
    end

    test "a cashier's manual discount is limited, an admin's isn't", ctx do
      {:ok, _} = Promotions.set_cashier_discount_limit(promo_admin(), "10")
      stock = stock_of(ctx.product)

      # Subtotal after the promotion: 18.000, so 10% is 1.800.
      assert sell(ctx.user, ctx.product, 2, %{discount: "1801"}) == {:error, :discount_over_limit}
      assert stock_of(ctx.product) == stock
      assert {:ok, _} = sell(ctx.user, ctx.product, 2, %{discount: "1800"})

      {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
      Zahlungs.ShiftsFixtures.shift_fixture(admin)
      assert {:ok, _} = sell(admin, ctx.product, 2, %{discount: "5000"})
    end

    test "a credit sale owes the total after the promotion", ctx do
      customer = Zahlungs.CustomersFixtures.customer_fixture()

      {:ok, _} =
        sell(ctx.user, ctx.product, 2, %{
          payment_method: "credit",
          customer_id: customer.id,
          amount_paid: "",
          due_date: Date.add(today(), 30)
        })

      assert Decimal.equal?(Customers.balance(customer), d("18000"))
    end

    test "reports show what promotions took off", ctx do
      {:ok, _} = sell(ctx.user, ctx.product, 2)
      plain = product_fixture(price: Decimal.new("5000"), stock: 5)
      {:ok, %{items: [plain_item]}} = sell(ctx.user, plain, 1)

      assert Decimal.equal?(plain_item.discount, d("0"))
      assert Decimal.equal?(plain_item.line_total, d("5000"))

      report = Sales.sales_report(store_scope(), today(), today())
      assert Decimal.equal?(report.promo_discount, d("2000"))
      assert Decimal.equal?(report.gross_sales, d("23000"))

      assert [row] = Promotions.report(store_scope(), today(), today())
      assert {row.promotion_id, row.name, row.items} == {ctx.promotion.id, ctx.promotion.name, 2}
      assert Decimal.equal?(row.discount, d("2000"))
      assert Decimal.equal?(row.revenue, d("18000"))
    end

    test "buy 2 get 1 over two products: sold as the screen shows it, stock and report too",
         ctx do
      category = category_fixture()
      product = &product_fixture(price: d(&1), stock: 5, category_id: category.id)
      # The cheap one is the older product, so the sale has the lines the other
      # way round than the screen: there the dear one was added first.
      cheap = product.("5000")
      dear = product.("25000")
      promotion = buy_get_fixture(2, 1, %{category_ids: [category.id]})

      cart = [
        %{product_id: dear.id, quantity: 2},
        %{product_id: cheap.id, quantity: 1}
      ]

      pay = fn expected ->
        Sales.create_sale(ctx.user, cart, %{amount_paid: "1000000", expected_total: expected})
      end

      assert pay.("55000") == {:error, :prices_changed}
      assert {:ok, sale} = pay.("50000")

      items = Map.new(sale.items, &{&1.product_id, &1})
      assert Decimal.equal?(items[dear.id].discount, 0)
      assert Decimal.equal?(items[dear.id].line_total, d("50000"))
      assert Decimal.equal?(items[cheap.id].discount, d("5000"))
      assert Decimal.equal?(items[cheap.id].line_total, 0)
      assert Decimal.equal?(items[cheap.id].unit_price, d("5000"))
      assert Decimal.equal?(sale.subtotal, d("50000"))
      assert Decimal.equal?(sale.total, d("50000"))
      assert {stock_of(dear), stock_of(cheap)} == {3, 4}

      # All three count for the promotion, with what was paid for them.
      assert [row] = Promotions.report(store_scope(), today(), today())
      assert {row.promotion_id, row.items} == {promotion.id, 3}
      assert Decimal.equal?(row.discount, d("5000"))
      assert Decimal.equal?(row.revenue, d("50000"))

      {:ok, _} = Sales.return_sale(sale, promo_admin())
      assert {stock_of(dear), stock_of(cheap)} == {5, 5}
    end
  end

  describe "minimum spend" do
    import Zahlungs.ShiftsFixtures

    alias Zahlungs.{Customers, Sales}

    # Four coffees and two breads are 108.000.
    setup do
      coffee =
        product_fixture(
          name: "Kopi Contoh",
          price: d("20000"),
          purchase_price: d("8000"),
          stock: 20,
          category_id: category_fixture(%{name: "Minuman Contoh"}).id
        )

      bread =
        product_fixture(
          name: "Roti Contoh",
          price: d("14000"),
          purchase_price: d("5000"),
          stock: 20,
          category_id: category_fixture(%{name: "Makanan Contoh"}).id
        )

      %{
        user: user_on_shift_fixture(),
        coffee: coffee,
        bread: bread,
        cart: [{coffee, 4}, {bread, 2}],
        promotion: spend_fixture("100000", "10000")
      }
    end

    defp buy(user, cart, payment \\ %{}) do
      Sales.create_sale(
        user,
        for({product, quantity} <- cart, do: %{product_id: product.id, quantity: quantity}),
        Map.merge(%{amount_paid: "1000000"}, payment)
      )
    end

    test "is taken off the note, and each item keeps its share", ctx do
      assert {:ok, sale} = buy(ctx.user, ctx.cart)

      assert {sale.promotion_id, sale.promotion_name} == {ctx.promotion.id, ctx.promotion.name}
      assert Decimal.equal?(sale.spend_discount, 10_000)
      assert Decimal.equal?(sale.subtotal, 98_000)
      assert Decimal.equal?(sale.discount, 0)
      assert Decimal.equal?(sale.total, 98_000)

      items = Map.new(sale.items, &{&1.product_id, &1})

      for {product, share, line_total} <- [
            {ctx.coffee, 7_407, 72_593},
            {ctx.bread, 2_593, 25_407}
          ] do
        item = items[product.id]
        assert Decimal.equal?(item.spend_discount, share)
        assert Decimal.equal?(item.line_total, line_total)
        assert Decimal.equal?(item.discount, 0)
        assert {item.promotion_id, item.promotion_name} == {nil, nil}
      end
    end

    # The screen has the lines as they were added, the sale by product.
    test "the sale agrees with the screen, whatever the order of its lines", ctx do
      cart = Enum.reverse(ctx.cart)

      assert buy(ctx.user, cart, %{expected_total: "108000"}) == {:error, :prices_changed}
      assert {:ok, sale} = buy(ctx.user, cart, %{expected_total: "98000"})
      assert Decimal.equal?(sale.total, 98_000)
    end

    test "nothing below it, nor from a promotion that doesn't run here", ctx do
      nothing = fn cart, total ->
        assert {:ok, sale} = buy(ctx.user, cart)
        assert {sale.promotion_id, sale.promotion_name} == {nil, nil}
        assert Decimal.equal?(sale.spend_discount, 0)
        assert Decimal.equal?(sale.total, total)
      end

      nothing.([{ctx.coffee, 4}], 80_000)

      for change <- [
            %{all_stores: false, store_ids: [store_fixture().id]},
            %{all_stores: true, starts_on: Date.add(today(), -9), ends_on: Date.add(today(), -1)},
            %{ends_on: Date.add(today(), 9), active: false}
          ] do
        {:ok, _} = Promotions.update_promotion(promo_admin(), ctx.promotion, change)
        nothing.(ctx.cart, 108_000)
      end
    end

    test "a manual discount is held to what is left", ctx do
      {:ok, _} = Promotions.set_cashier_discount_limit(promo_admin(), "10")

      assert buy(ctx.user, ctx.cart, %{discount: "9801"}) == {:error, :discount_over_limit}
      assert {:ok, sale} = buy(ctx.user, ctx.cart, %{discount: "9800"})
      assert Decimal.equal?(sale.total, 88_200)

      admin = admin()
      shift_fixture(admin)
      assert buy(admin, ctx.cart, %{discount: "98001"}) == {:error, :invalid_discount}
      assert {:ok, _} = buy(admin, ctx.cart, %{discount: "98000"})
    end

    test "a credit sale owes the total after it", ctx do
      customer = Zahlungs.CustomersFixtures.customer_fixture()

      {:ok, _} =
        buy(ctx.user, ctx.cart, %{
          payment_method: "credit",
          customer_id: customer.id,
          amount_paid: "",
          due_date: Date.add(today(), 30)
        })

      assert Decimal.equal?(Customers.balance(customer), 98_000)
    end

    test "the reports are net of it and say what it took off", ctx do
      {:ok, _} = buy(ctx.user, ctx.cart)

      report = Sales.sales_report(store_scope(), today(), today())
      assert Decimal.equal?(report.revenue, 98_000)
      assert Decimal.equal?(report.gross_sales, 98_000)
      assert Decimal.equal?(report.promo_discount, 10_000)
      assert Decimal.equal?(report.gross_profit, 56_000)

      top = Map.new(Sales.top_products(store_scope(), today(), today()), &{&1.name, &1.revenue})
      assert Decimal.equal?(top["Kopi Contoh"], 72_593)
      assert Decimal.equal?(top["Roti Contoh"], 25_407)

      by_category =
        Map.new(Sales.sales_by_category(store_scope(), today(), today()), &{&1.category, &1})

      assert Decimal.equal?(by_category["Minuman Contoh"].revenue, 72_593)

      assert [row] = Promotions.report(store_scope(), today(), today())
      assert {row.promotion_id, row.name, row.items} == {ctx.promotion.id, ctx.promotion.name, 6}
      assert Decimal.equal?(row.discount, 10_000)
      assert Decimal.equal?(row.revenue, 98_000)
    end

    test "with a product promotion both count, and both are reported", ctx do
      own = promotion_fixture(%{product_ids: [ctx.coffee.id], value: "5"})
      # 80.000 less 4.000, and 28.000.
      assert {:ok, sale} = buy(ctx.user, ctx.cart)
      assert Decimal.equal?(sale.total, 94_000)
      assert sale.promotion_id == ctx.promotion.id

      assert Decimal.equal?(
               Sales.sales_report(store_scope(), today(), today()).promo_discount,
               14_000
             )

      assert [first, second] = Promotions.report(store_scope(), today(), today())
      assert {first.promotion_id, second.promotion_id} == {ctx.promotion.id, own.id}
      assert Decimal.equal?(first.discount, 10_000)
      assert Decimal.equal?(second.discount, 4_000)
    end

    test "consignment goods in the note stay out of it", ctx do
      consigned =
        product_fixture(
          price: d("30000"),
          purchase_price: d("20000"),
          consignment: true,
          supplier_id: supplier_fixture().id
        )

      assert {:ok, sale} = buy(ctx.user, [{ctx.coffee, 4}, {consigned, 1}])
      assert Decimal.equal?(sale.total, 110_000)

      assert {:ok, sale} = buy(ctx.user, [{ctx.coffee, 5}, {consigned, 1}])
      assert Decimal.equal?(sale.total, 120_000)
      item = Enum.find(sale.items, & &1.consignment)
      assert Decimal.equal?(item.spend_discount, 0)
      assert Decimal.equal?(item.line_total, 30_000)

      assert [settled] = Sales.consignment_settlement(store_scope(), today(), today())
      assert {settled.qty_sold, Decimal.to_integer(settled.revenue)} == {2, 60_000}
      assert Decimal.equal?(settled.payable, 40_000)

      assert [%{items: 5} = row] = Promotions.report(store_scope(), today(), today())
      assert Decimal.equal?(row.revenue, 90_000)
    end

    test "a returned sale is out of the reports", ctx do
      {:ok, sale} = buy(ctx.user, ctx.cart)
      assert {:ok, _} = Sales.return_sale(sale, promo_admin())

      assert Promotions.report(store_scope(), today(), today()) == []
      report = Sales.sales_report(store_scope(), today(), today())
      assert Decimal.equal?(report.promo_discount, 0)
      assert {stock_of(ctx.coffee), stock_of(ctx.bread)} == {20, 20}
    end
  end

  describe "saving and selling, safely" do
    import Zahlungs.ShiftsFixtures

    alias Zahlungs.Sales

    defp queries_of(fun) do
      test_pid = self()
      handler = "promo-queries-#{inspect(test_pid)}"

      :telemetry.attach(
        handler,
        [:zahlungs, :repo, :query],
        fn _event, _measure, meta, _ ->
          if self() == test_pid, do: send(test_pid, {:query, meta.query})
        end,
        nil
      )

      try do
        fun.()
      after
        :telemetry.detach(handler)
      end

      collect([])
    end

    defp collect(acc) do
      receive do
        {:query, query} -> collect([query | acc])
      after
        0 -> Enum.reverse(acc)
      end
    end

    # A DELETE by promotion_id gap-locks the index under REPEATABLE READ, and
    # two admins saving at once then deadlock on the inserts that follow.
    test "saving a promotion deletes old links by their own ids only" do
      product = product_fixture()

      created =
        queries_of(fn ->
          {:ok, _} =
            Promotions.create_promotion(promo_admin(), %{
              name: "Baru #{System.unique_integer([:positive])}",
              kind: "percent",
              value: "5",
              starts_on: today(),
              ends_on: today(),
              product_ids: [product.id]
            })
        end)

      refute Enum.any?(created, &(&1 =~ "DELETE"))

      promotion = promotion_fixture()

      updated =
        queries_of(fn ->
          {:ok, _} =
            Promotions.update_promotion(promo_admin(), promotion, %{product_ids: [product.id]})
        end)

      deletes = Enum.filter(updated, &(&1 =~ "DELETE"))
      assert deletes != []
      refute Enum.any?(deletes, &(&1 =~ "`promotion_id`"))
      assert Promotions.get_promotion!(promotion.id).product_ids == [product.id]
    end

    test "a sale whose total differs from the screen's is refused" do
      user = user_on_shift_fixture()
      product = product_fixture(price: Decimal.new("10000"), stock: 5)
      promotion_fixture(%{product_ids: [product.id]})
      cart = [%{product_id: product.id, quantity: 1}]

      assert Sales.create_sale(user, cart, %{amount_paid: "10000", expected_total: "10000"}) ==
               {:error, :prices_changed}

      assert stock_of(product) == 5

      assert {:ok, _} =
               Sales.create_sale(user, cart, %{amount_paid: "9000", expected_total: "9000"})
    end
  end
end
