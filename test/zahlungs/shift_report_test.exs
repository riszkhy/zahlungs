defmodule Zahlungs.ShiftReportTest do
  use Zahlungs.DataCase, async: true

  import Zahlungs.AccountsFixtures
  import Zahlungs.CatalogFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{Sales, Shifts}

  defp d(v), do: Decimal.new(v)

  setup do
    cashier = user_on_shift_fixture()
    %{cashier: cashier, shift: Shifts.current_shift(cashier)}
  end

  defp sell(user, product, payment) do
    {:ok, sale} = Sales.create_sale(user, [%{product_id: product.id, quantity: 1}], payment)
    sale
  end

  test "breaks the sales down by method and money", ctx do
    account = transfer_account_fixture()
    p10 = product_fixture(price: d("10000"))
    p5 = product_fixture(price: d("5000"))
    p7 = product_fixture(price: d("7000"))
    p3 = product_fixture(price: d("3000"))
    promo = product_fixture(price: d("2000"))

    Zahlungs.PromotionsFixtures.promotion_fixture(%{product_ids: [promo.id], value: "10"})

    sell(ctx.cashier, p10, %{amount_paid: "20000", discount: "1000", tax: "500"})
    sell(ctx.cashier, p5, %{payment_method: "qris", amount_paid: "5000"})
    sell(ctx.cashier, p7, %{payment_method: "card", amount_paid: "7000"})

    sell(ctx.cashier, p3, %{
      payment_method: "transfer",
      amount_paid: "3000",
      transfer_account_id: account.id
    })

    sell(ctx.cashier, promo, %{amount_paid: "2000"})

    report = Shifts.shift_report(ctx.shift)
    methods = Map.new(report.by_method)

    assert Enum.map(report.by_method, &elem(&1, 0)) == ~w(cash qris card transfer)
    assert Decimal.equal?(methods["cash"], d("11300"))
    assert Decimal.equal?(methods["qris"], d("5000"))
    assert Decimal.equal?(methods["card"], d("7000"))
    assert Decimal.equal?(methods["transfer"], d("3000"))
    assert Decimal.equal?(report.manual_discount, d("1000"))
    assert Decimal.equal?(report.tax, d("500"))
    assert Decimal.equal?(report.promo_discount, d("200"))
    assert Decimal.equal?(report.net, report.sales_total)

    assert Decimal.equal?(
             report.gross,
             report.net
             |> Decimal.add(report.promo_discount)
             |> Decimal.add(report.manual_discount)
             |> Decimal.sub(report.tax)
           )

    assert Decimal.equal?(report.gross, d("27000"))
    assert [{"Bank Contoh " <> _, _}] = report.transfers
  end

  test "a minimum spend is part of the promotions, and the money adds up", ctx do
    import Zahlungs.PromotionsFixtures

    p60 = product_fixture(price: d("60000"))
    p56 = product_fixture(price: d("56000"))
    promotion_fixture(%{product_ids: [p60.id], value: "10"})
    spend_fixture("100000", "10000")

    {:ok, sale} =
      Sales.create_sale(
        ctx.cashier,
        [%{product_id: p60.id, quantity: 1}, %{product_id: p56.id, quantity: 1}],
        %{amount_paid: "100000", discount: "5000", tax: "1000"}
      )

    assert Decimal.equal?(sale.total, d("96000"))

    report = Shifts.shift_report(ctx.shift)
    assert Decimal.equal?(report.gross, d("116000"))
    assert Decimal.equal?(report.promo_discount, d("16000"))
    assert Decimal.equal?(report.manual_discount, d("5000"))
    assert Decimal.equal?(report.tax, d("1000"))
    assert Decimal.equal?(report.net, d("96000"))
  end

  test "expected cash equals the shift summary", ctx do
    sell(ctx.cashier, product_fixture(price: d("10000")), %{amount_paid: "10000"})
    {:ok, _} = Shifts.add_cash_movement(ctx.shift, %{"category" => "cash_in", "amount" => "5000"})

    {:ok, _} =
      Shifts.add_cash_movement(ctx.shift, %{"category" => "cash_drop", "amount" => "3000"})

    {:ok, _} = Shifts.add_cash_movement(ctx.shift, %{"category" => "expense", "amount" => "1000"})

    report = Shifts.shift_report(ctx.shift)

    assert Decimal.equal?(report.expected_cash, Shifts.shift_summary(ctx.shift).expected_cash)

    assert [{"cash_drop", drop}, {"expense", expense}] = report.cash_out_by_category
    assert Decimal.equal?(drop, d("3000"))
    assert Decimal.equal?(expense, d("1000"))
  end

  test "returns and voids are counted, a return after close is flagged", ctx do
    {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
    shift_fixture(admin)
    product = product_fixture(price: d("4000"), stock: 10)

    returned = sell(ctx.cashier, product, %{amount_paid: "4000"})
    voided = sell(ctx.cashier, product, %{amount_paid: "4000"})
    later = sell(ctx.cashier, product, %{amount_paid: "4000"})

    {:ok, _} = Sales.return_sale(returned, admin)
    {:ok, _} = Sales.void_sale(voided, admin, "salah input")
    {:ok, closed} = Shifts.close_shift(ctx.shift, "4000")
    {:ok, _} = Sales.return_sale(later, admin)

    report = Shifts.shift_report(closed)
    assert report.returns.count == 2
    assert report.returns.after_close == 1
    assert Decimal.equal?(report.returns.total, d("8000"))
    assert report.voids.count == 1
    assert Decimal.equal?(report.voids.total, d("4000"))
  end

  test "a void after the shift closed is flagged too", ctx do
    {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
    shift_fixture(admin)
    sale = sell(ctx.cashier, product_fixture(price: d("4000"), stock: 5), %{amount_paid: "4000"})
    {:ok, closed} = Shifts.close_shift(ctx.shift, "4000")
    {:ok, _} = Sales.void_sale(sale, admin, "salah input")

    report = Shifts.shift_report(closed)
    assert report.voids.count == 1
    assert report.voids.after_close == 1
  end

  test "an empty shift reports zeros", ctx do
    report = Shifts.shift_report(ctx.shift)
    assert report.transactions == 0
    assert report.by_method == []
    assert report.returns.count == 0
    assert report.voids.count == 0
    assert report.cash_out_by_category == []
    assert Decimal.equal?(report.gross, 0)
  end
end
