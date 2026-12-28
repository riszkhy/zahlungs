defmodule Zahlungs.DailyReportTest do
  use Zahlungs.DataCase, async: true

  import Zahlungs.AccountsFixtures
  import Zahlungs.CatalogFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{LocalTime, Repo, Sales, Shifts}

  @money_keys ~w(opening_cash sales_total cash_total noncash_total credit_total
                 credit_down_payment payments_cash payments_noncash cash_in cash_out
                 service_total service_cash_total expected_cash gross promo_discount
                 manual_discount tax net)a

  defp d(v), do: Decimal.new(v)

  defp admin_scope(chosen \\ nil) do
    {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
    Zahlungs.Scope.for_user(admin, chosen || default_store().id)
  end

  defp sell(user, product, payment) do
    {:ok, sale} = Sales.create_sale(user, [%{product_id: product.id, quantity: 1}], payment)
    sale
  end

  defp move(shift, opened_at),
    do: shift |> Ecto.Changeset.change(opened_at: opened_at) |> Repo.update!()

  defp today, do: LocalTime.today(default_store())

  test "sums the shifts of the day" do
    account = transfer_account_fixture()
    a = user_on_shift_fixture()
    b = user_on_shift_fixture()
    sell(a, product_fixture(price: d("10000")), %{amount_paid: "10000"})
    sell(a, product_fixture(price: d("4000")), %{payment_method: "qris", amount_paid: "4000"})
    sell(b, product_fixture(price: d("7000")), %{amount_paid: "10000", discount: "500"})

    sell(b, product_fixture(price: d("3000")), %{
      payment_method: "transfer",
      amount_paid: "3000",
      transfer_account_id: account.id
    })

    {:ok, _} = Shifts.close_shift(Shifts.current_shift(a), d("10000"))

    {:ok, report} = Shifts.daily_report(admin_scope(), today())
    assert length(report.shifts) == 2
    reports = Enum.map(report.shifts, & &1.report)

    for key <- @money_keys do
      sum = Enum.reduce(reports, d("0"), &Decimal.add(&1[key], &2))
      assert Decimal.equal?(report.totals[key], sum), "#{key}"
    end

    assert report.totals.transactions == Enum.sum(Enum.map(reports, & &1.transactions))
    methods = Map.new(report.totals.by_method)
    assert Enum.map(report.totals.by_method, &elem(&1, 0)) == ~w(cash qris transfer)
    assert Decimal.equal?(methods["cash"], d("16500"))
    assert [{_label, transfer}] = report.totals.transfers
    assert Decimal.equal?(transfer, d("3000"))
  end

  test "what a minimum spend took off adds up over the shifts" do
    Zahlungs.PromotionsFixtures.spend_fixture("50000", "5000")

    for price <- ["60000", "80000"],
        do: sell(user_on_shift_fixture(), product_fixture(price: d(price)), %{amount_paid: price})

    {:ok, %{totals: totals}} = Shifts.daily_report(admin_scope(), today())
    assert Decimal.equal?(totals.gross, d("140000"))
    assert Decimal.equal?(totals.promo_discount, d("10000"))
    assert Decimal.equal?(totals.net, d("130000"))
  end

  test "a shift belongs to its local opening date" do
    a = user_on_shift_fixture()
    b = user_on_shift_fixture()
    shift_a = move(Shifts.current_shift(a), ~N[2026-12-17 16:30:00])
    shift_b = move(Shifts.current_shift(b), ~N[2026-12-17 17:30:00])
    scope = admin_scope()

    {:ok, day17} = Shifts.daily_report(scope, ~D[2026-12-17])
    {:ok, day18} = Shifts.daily_report(scope, ~D[2026-12-18])
    assert Enum.map(day17.shifts, & &1.shift.id) == [shift_a.id]
    assert Enum.map(day18.shifts, & &1.shift.id) == [shift_b.id]
  end

  test "leaves out other stores" do
    mine = Shifts.current_shift(user_on_shift_fixture())
    other_store = store_fixture()
    other_user = user_fixture(store_id: other_store.id)
    shift_fixture(other_user)

    {:ok, report} = Shifts.daily_report(admin_scope(), today())
    assert Enum.map(report.shifts, & &1.shift.id) == [mine.id]
  end

  test "open shifts make it provisional" do
    a = user_on_shift_fixture()
    b = user_on_shift_fixture()
    sell(a, product_fixture(price: d("8000")), %{amount_paid: "8000"})
    {:ok, closed} = Shifts.close_shift(Shifts.current_shift(a), d("10000"))
    open = Shifts.current_shift(b)

    {:ok, report} = Shifts.daily_report(admin_scope(), today())
    refute report.final?
    assert Enum.map(report.open_shifts, & &1.id) == [open.id]
    assert Decimal.equal?(report.totals.counted_cash, d("10000"))
    assert Decimal.equal?(report.totals.variance, closed.variance)
    assert Decimal.equal?(report.totals.closed_expected_cash, closed.expected_cash)
  end

  test "all shifts open: no counted cash and no variance" do
    user_on_shift_fixture()
    {:ok, report} = Shifts.daily_report(admin_scope(), today())
    assert report.totals.counted_cash == nil
    assert report.totals.variance == nil
    assert report.totals.closed_expected_cash == nil
  end

  test "an empty day" do
    {:ok, report} = Shifts.daily_report(admin_scope(), ~D[2020-01-01])
    assert report.shifts == []
    assert report.final?
    assert Decimal.equal?(report.totals.net, 0)
    assert report.totals.by_method == []
    assert report.totals.transactions == 0
  end

  test "all stores is refused" do
    assert Shifts.daily_report(admin_scope("all"), today()) == {:error, :no_store}
  end
end
