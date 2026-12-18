defmodule Zahlungs.HomeTest do
  @moduledoc "The figures an admin's home is made of (`Zahlungs.Home`)."
  use Zahlungs.DataCase, async: true

  import Ecto.Query, only: [from: 2]
  import Zahlungs.AccountsFixtures
  import Zahlungs.CatalogFixtures
  import Zahlungs.CustomersFixtures
  import Zahlungs.ServicesFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{Catalog, Home, LocalTime, Repo, Sales, Shifts}
  alias Zahlungs.Sales.Sale
  alias Zahlungs.Services.Transaction
  alias Zahlungs.Shifts.Shift

  defp admin do
    {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
    admin
  end

  # A cashier on shift in `store`, and a product with stock there.
  defp cashier_in(store) do
    cashier = user_on_shift_fixture(%{store_id: store.id})
    product = product_fixture(price: Decimal.new("1000"), stock: 0)
    {:ok, product} = Catalog.update_product(store_scope(store), product, %{stock: 100})
    {cashier, product}
  end

  defp sell(cashier, product, quantity \\ 1) do
    {:ok, sale} =
      Sales.create_sale(cashier, [%{product_id: product.id, quantity: quantity}], %{
        amount_paid: "100000"
      })

    sale
  end

  defp move_sale(sale, at),
    do: Repo.update_all(from(s in Sale, where: s.id == ^sale.id), set: [inserted_at: at])

  defp open_since(user, at) do
    shift = Shifts.current_shift(user)
    Repo.update_all(from(s in Shift, where: s.id == ^shift.id), set: [opened_at: at])
    shift
  end

  # A service recorded in `store`, from a deposit account of its own.
  defp service_in(store) do
    assign_account(store, deposit_account_fixture())
    cashier = user_on_shift_fixture(%{store_id: store.id})
    service_fixture(cashier, service_product_fixture())
  end

  defp set_service(service, changes),
    do: Repo.update_all(from(t in Transaction, where: t.id == ^service.id), set: changes)

  test "sums today's sales of the store" do
    {cashier, product} = cashier_in(default_store())
    sell(cashier, product, 2)

    overview = Home.admin_overview(store_scope())

    assert Decimal.equal?(overview.sales_today.total, Decimal.new("2000"))
    assert overview.sales_today.count == 1
    assert overview.sales_by_store == nil
  end

  test "every active store, Rp 0 included" do
    {cashier, product} = cashier_in(default_store())
    sell(cashier, product)
    quiet = store_fixture()
    closed = store_fixture()
    {:ok, _} = Zahlungs.Stores.update_store(closed, %{active: false})

    rows = Home.admin_overview(all_stores_scope(admin())).sales_by_store
    by_id = Map.new(rows, &{&1.store.id, &1})

    assert by_id[default_store().id].count == 1
    assert Decimal.equal?(by_id[quiet.id].total, Decimal.new(0))
    assert by_id[quiet.id].count == 0
    refute Map.has_key?(by_id, closed.id)
    assert Enum.map(rows, & &1.store.name) == Enum.sort(Enum.map(rows, & &1.store.name))
  end

  test "each store's day on its own clock" do
    far = store_fixture(%{utc_offset_hours: -10})
    {cashier, product} = cashier_in(far)
    today = LocalTime.today(far)
    {start, _} = LocalTime.day_range(today, today, far)

    move_sale(sell(cashier, product), NaiveDateTime.add(start, -60))
    move_sale(sell(cashier, product), NaiveDateTime.add(start, 60))

    rows = Home.admin_overview(all_stores_scope(admin())).sales_by_store
    row = Enum.find(rows, &(&1.store.id == far.id))

    assert row.count == 1
  end

  test "one store's figures only" do
    now = NaiveDateTime.utc_now()
    other = store_fixture()

    here = service_in(default_store())
    there = service_in(other)

    for service <- [here, there] do
      set_service(service, status: "failed", channel: "api", refunded_at: nil)
    end

    here_review = service_in(default_store())
    there_review = service_in(other)
    for service <- [here_review, there_review], do: set_service(service, review_reason: "uji")

    {there_cashier, _} = cashier_in(other)
    open_since(there_cashier, NaiveDateTime.add(now, -3 * 86_400))

    actions = Home.admin_overview(store_scope(), now).actions

    assert actions[:refunds_due] == 1
    assert actions[:in_review] == 1
    assert actions[:long_shifts] == 0
  end

  test "the 24 hour line" do
    now = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)
    on_the_line = open_since(user_on_shift_fixture(), NaiveDateTime.add(now, -86_400))
    past_it = open_since(user_on_shift_fixture(), NaiveDateTime.add(now, -86_401))

    overview = Home.admin_overview(store_scope(), now)
    long = Map.new(overview.open_shifts, &{&1.shift.id, &1.long?})

    assert long[on_the_line.id] == false
    assert long[past_it.id] == true
    assert overview.actions[:long_shifts] == 1
    assert Enum.map(overview.open_shifts, & &1.shift.id) == [past_it.id, on_the_line.id]
  end

  test "overdue receivables count customers" do
    before = Home.admin_overview(store_scope()).actions[:overdue_receivables]

    {cashier, product} = cashier_in(default_store())
    customer = customer_fixture()

    {:ok, sale} =
      Sales.create_sale(cashier, [%{product_id: product.id, quantity: 1}], %{
        payment_method: "credit",
        customer_id: customer.id,
        amount_paid: "",
        due_date: Date.add(LocalTime.today(default_store()), 30)
      })

    Repo.update_all(from(s in Sale, where: s.id == ^sale.id),
      set: [due_date: Date.add(LocalTime.today(default_store()), -3)]
    )

    assert Home.admin_overview(store_scope()).actions[:overdue_receivables] == before + 1
  end

  # How many queries `fun` runs in this process.
  defp count_queries(fun) do
    me = self()
    ref = make_ref()
    handler = "count-queries-#{inspect(ref)}"

    :telemetry.attach(
      handler,
      [:zahlungs, :repo, :query],
      fn _, _, _, _ ->
        if self() == me, do: send(me, {ref, :query})
      end,
      nil
    )

    try do
      fun.()
      count_messages(ref, 0)
    after
      :telemetry.detach(handler)
    end
  end

  defp count_messages(ref, n) do
    receive do
      {^ref, :query} -> count_messages(ref, n + 1)
    after
      0 -> n
    end
  end

  test "the number of queries doesn't grow with debtors" do
    {cashier, product} = cashier_in(default_store())
    past = Date.add(LocalTime.today(default_store()), -3)

    owe = fn ->
      customer = customer_fixture()

      {:ok, sale} =
        Sales.create_sale(cashier, [%{product_id: product.id, quantity: 1}], %{
          payment_method: "credit",
          customer_id: customer.id,
          amount_paid: "",
          due_date: Date.add(LocalTime.today(default_store()), 30)
        })

      Repo.update_all(from(s in Sale, where: s.id == ^sale.id), set: [due_date: past])
    end

    owe.()
    one = count_queries(fn -> Home.admin_overview(store_scope()) end)

    for _ <- 1..4, do: owe.()
    five = count_queries(fn -> Home.admin_overview(store_scope()) end)

    assert five == one
  end

  test "actions keep their order" do
    overview = Home.admin_overview(store_scope())

    assert Keyword.keys(overview.actions) ==
             [
               :table_orders,
               :long_shifts,
               :refunds_due,
               :in_review,
               :overdue_receivables,
               :low_stock
             ]
  end

  describe "top_today" do
    test "top_today is nil outside a coffee store" do
      assert Home.admin_overview(store_scope()).top_today == nil
    end

    test "top_today lists a coffee store's best sellers of today, most sold first" do
      kedai = coffee_store_fixture()
      {cashier, a} = cashier_in(kedai)
      {_, b} = cashier_in(kedai)
      sell(cashier, a, 3)
      sell(cashier, b, 1)

      {other_cashier, c} = cashier_in(coffee_store_fixture())
      sell(other_cashier, c, 9)

      top = Home.admin_overview(store_scope(kedai)).top_today

      assert Enum.map(top, &{&1.name, Decimal.to_integer(&1.quantity)}) == [
               {a.name, 3},
               {b.name, 1}
             ]
    end

    test "a returned sale doesn't count" do
      kedai = coffee_store_fixture()
      {cashier, product} = cashier_in(kedai)
      {:ok, _} = cashier |> sell(product, 2) |> Sales.return_sale()

      assert Home.admin_overview(store_scope(kedai)).top_today == []
    end
  end

  describe "table_setup" do
    test "table_setup lists the coffee stores without tables" do
      kedai = coffee_store_fixture()
      assert kedai.id in Enum.map(Home.admin_overview(store_scope(kedai)).table_setup, & &1.id)
      assert Home.admin_overview(store_scope()).table_setup == []
    end
  end
end
