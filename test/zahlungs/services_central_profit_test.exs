defmodule Zahlungs.ServicesCentralProfitTest do
  @moduledoc "What central services earned the platform operator."
  # Not async: the operator's products and account are the whole platform's.
  use Zahlungs.DataCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.CentralServicesFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{Accounts, CentralServices, LocalTime, Services, ServiceWallets}
  alias Zahlungs.Services.{CentralCatalog, CentralDesk, CentralProfit, Transaction}
  alias Zahlungs.Services.Provider.Sbi.StubClient

  # A day of their own, so nothing else in the database is in the report.
  @day ~D[2020-01-15]

  setup do
    clear_central_services()
    org = default_org()
    operator = superadmin_fixture()
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    central_account_fixture(operator)
    {:ok, _} = CentralServices.set_source(operator, org.id, "central")
    central = central_product_fixture(operator, %{"name" => "Pulsa Contoh"})
    margins = %{"margin_type" => "amount", "margin_value" => "1600", "price_rounding" => "0"}
    {:ok, 1} = CentralCatalog.set_margins(admin, [central.id], margins)
    [product] = Services.list_products()
    {:ok, _} = ServiceWallets.top_up(operator, org.id, %{"amount" => "500000"})

    %{
      operator: operator,
      org: org,
      admin: admin,
      product: product,
      cashier: user_on_shift_fixture()
    }
  end

  # Harga usaha 10.400, modal SBI 10.150, made at local noon of @day.
  defp sold(ctx, status, changes \\ []) do
    StubClient.expect("topup", {:error, :timeout})

    {:ok, service} =
      Services.record(ctx.cashier, ctx.product.id, %{
        "customer_ref" => "081234567890",
        "payment_method" => "cash",
        "amount_paid" => "12000"
      })

    if status, do: {:ok, _} = Services.apply_result(service.id, %{status: status})
    set(service, Keyword.put_new(changes, :inserted_at, local(~T[12:00:00])))
  end

  defp local(time, day \\ @day) do
    {start, _} = LocalTime.day_range(day, day)
    NaiveDateTime.add(start, time |> Time.diff(~T[00:00:00]))
  end

  defp set(service, changes) do
    Repo.update_all(where(Transaction, id: ^service.id), set: changes)
    service
  end

  defp of_another(service, name) do
    org = organization_fixture(%{name: name})
    store = in_org(org, fn -> store_fixture() end)
    set(service, store_id: store.id)
    org
  end

  defp report(ctx, from \\ @day, to \\ @day) do
    {:ok, report} = CentralProfit.report(ctx.operator, from, to)
    report
  end

  defp act(ctx, service, action, attrs \\ %{}) do
    {:ok, _} = CentralDesk.act(ctx.operator, service.id, action, attrs)
  end

  # The figures of a row or a report as integers.
  defp sums(%{count: count, price: price, cost: cost, profit: profit}),
    do: [
      count | Enum.map([price, cost, profit], &(&1 |> Decimal.round() |> Decimal.to_integer()))
    ]

  test "an empty range is all zeros", ctx do
    report = report(ctx)
    assert sums(report) == [0, 0, 0, 0]
    assert {report.by_organization, report.by_category} == {[], []}
    assert {report.unknown_cost, report.in_review} == {0, 0}
    assert report.decided_failures.count == 0
    assert Decimal.equal?(report.decided_failures.cost, 0)
  end

  test "sums successes per organization and category, the largest profit first", ctx do
    sold(ctx, :success)
    other = ctx |> sold(:success, category: "token_pln") |> of_another("Toko Contoh")
    sold(ctx, :success)

    report = report(ctx)
    assert sums(report) == [3, 31_200, 30_450, 750]

    assert Enum.map(report.by_organization, &{&1.id, &1.name, sums(&1)}) == [
             {ctx.org.id, ctx.org.name, [2, 20_800, 20_300, 500]},
             {other.id, "Toko Contoh", [1, 10_400, 10_150, 250]}
           ]

    assert Enum.map(report.by_category, &{&1.category, sums(&1)}) == [
             {"pulsa", [2, 20_800, 20_300, 500]},
             {"token_pln", [1, 10_400, 10_150, 250]}
           ]
  end

  test "a cost above harga usaha is a loss", ctx do
    sold(ctx, :success, provider_cost: 10_600)
    assert ctx |> report() |> sums() == [1, 10_400, 10_600, -200]
  end

  test "a success without a cost is only named", ctx do
    sold(ctx, :success)
    sold(ctx, :success, provider_cost: nil)
    report = report(ctx)
    assert report.unknown_cost == 1
    assert sums(report) == [1, 10_400, 10_150, 250]
    assert report.by_organization |> hd() |> sums() == [1, 10_400, 10_150, 250]
  end

  test "failures by the operator's decision are named, SBI's own aren't", ctx do
    reviewed = sold(ctx, :success)
    {:ok, _} = Services.apply_result(reviewed.id, %{status: :refunded})
    act(ctx, reviewed, "refund")
    act(ctx, sold(ctx, :success), "correct_failed", %{"reason" => "uji"})
    act(ctx, sold(ctx, nil), "mark_failed", %{"reason" => "uji"})
    sold(ctx, :failed)
    sold(ctx, nil)

    report = report(ctx)
    assert report.decided_failures.count == 3
    assert Decimal.equal?(report.decided_failures.cost, 30_450)
    assert report.decided_failures.dates == [@day]
    assert report.decided_failures.unknown_cost == 0
    assert sums(report) == [0, 0, 0, 0]
  end

  test "decided failures name their days, and those without a cost", ctx do
    next = Date.add(@day, 1)

    for {day, cost} <- [{next, 10_150}, {@day, nil}, {next, 10_150}] do
      service = sold(ctx, :success, inserted_at: local(~T[00:00:00], day), provider_cost: cost)
      act(ctx, service, "correct_failed", %{"reason" => "uji"})
    end

    failures = report(ctx, @day, next).decided_failures
    assert %{count: 3, unknown_cost: 1, dates: [@day, ^next]} = failures
    assert Decimal.equal?(failures.cost, 20_300)
  end

  test "a correction shows at once", ctx do
    service = sold(ctx, :success)
    assert report(ctx).count == 1
    act(ctx, service, "correct_failed", %{"reason" => "uji"})
    assert report(ctx).count == 0
    act(ctx, service, "correct_success", %{"reason" => "uji"})
    assert %{count: 1, decided_failures: %{count: 0}} = report(ctx)
  end

  test "one in review is counted as that, and a success still summed", ctx do
    success = sold(ctx, :success)
    {:ok, _} = Services.apply_result(success.id, %{status: :refunded})
    failed = sold(ctx, :success)
    act(ctx, failed, "correct_failed", %{"reason" => "uji"})
    {:ok, _} = Services.apply_result(failed.id, %{status: :success})

    report = report(ctx)
    assert report.in_review == 2
    assert report.count == 1
    # Not decided any more: it waits for the operator again.
    assert report.decided_failures.count == 0
  end

  test "a day is the default zone's, both ends included", ctx do
    sold(ctx, :success, inserted_at: local(~T[00:00:00]))
    sold(ctx, :success, inserted_at: local(~T[23:59:59]))
    sold(ctx, :success, inserted_at: local(~T[23:59:59], Date.add(@day, -1)))
    sold(ctx, :success, inserted_at: local(~T[00:00:00], Date.add(@day, 1)))
    assert report(ctx).count == 2
    assert report(ctx, Date.add(@day, -1), Date.add(@day, 1)).count == 4
  end

  test "own services stay out; an organization that left or was suspended stays in", ctx do
    sold(ctx, :success, source: "own")
    sold(ctx, :success)
    {:ok, _} = CentralServices.set_source(ctx.operator, ctx.org.id, "own")

    Repo.update_all(where(Zahlungs.Organizations.Organization, id: ^ctx.org.id),
      set: [status: "suspended"]
    )

    assert report(ctx).count == 1
  end

  test "is worked out without an organization, for the operator only", ctx do
    sold(ctx, :success)
    Repo.put_org_id(nil)
    assert report(ctx).count == 1

    Repo.update_all(where(Accounts.User, id: ^ctx.operator.id), [set: [role: "admin"]],
      skip_org_id: true
    )

    for user <- [ctx.admin, ctx.cashier, ctx.operator],
        do: assert(CentralProfit.report(user, @day, @day) == {:error, :not_platform_admin})
  end

  test "a range must run forward", ctx do
    assert CentralProfit.report(ctx.operator, @day, Date.add(@day, -1)) ==
             {:error, :invalid_range}
  end
end
