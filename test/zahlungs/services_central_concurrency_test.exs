defmodule Zahlungs.ServicesCentralConcurrencyTest do
  @moduledoc """
  The prepaid balance under real concurrency: every process has its own
  database connection and commits, which the sandbox can't show. The rows are
  this file's own and deleted afterwards.
  """
  use ExUnit.Case, async: false

  import Ecto.Query
  import Zahlungs.AccountsFixtures
  import Zahlungs.CentralServicesFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures

  alias Ecto.Adapters.SQL.Sandbox
  alias Zahlungs.{Accounts, CentralServices, Repo, Services, ServiceWallets}
  alias Zahlungs.Services.{CentralCatalog, CentralDesk}
  alias Zahlungs.Services.Provider.Sbi.StubClient

  setup do
    ctx = committed(&prepare/0)
    on_exit(fn -> committed(fn -> clean_up(ctx) end) end)
    ctx
  end

  defp committed(fun), do: Sandbox.unboxed_run(Repo, fun)

  defp prepare do
    # What is saved here is committed: never over an operator's real account.
    if Repo.exists?("central_service_accounts") do
      raise "this database has a central service account: run the tests on their own database"
    end

    org = default_org()
    operator = superadmin_fixture()
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    central_account_fixture(operator)
    {:ok, _} = CentralServices.set_source(operator, org.id, "central")
    central = central_product_fixture(operator)
    unset = central_product_fixture(operator)

    margins = %{
      "margin_type" => "amount",
      "margin_value" => "1600",
      "price_rounding" => "0"
    }

    {:ok, 1} = CentralCatalog.set_margins(admin, [central.id], margins)
    [product] = Services.list_products()
    cashiers = [user_on_shift_fixture(), user_on_shift_fixture()]

    %{
      org: org,
      operator: operator,
      central: central,
      unset: unset,
      product: product,
      cashiers: cashiers
    }
  end

  defp clean_up(%{org: org} = ctx) do
    stores = Repo.all(from s in "stores", where: s.organization_id == ^org.id, select: s.id)
    users = Repo.all(from u in "users", where: u.organization_id == ^org.id, select: u.id)
    users = [ctx.operator.id | users]

    Repo.delete_all(from e in "service_wallet_entries", where: e.organization_id == ^org.id)
    Repo.delete_all(from w in "service_wallets", where: w.organization_id == ^org.id)
    Repo.delete_all(from t in "service_transactions", where: t.store_id in ^stores)
    Repo.delete_all(from s in "cashier_shifts", where: s.store_id in ^stores)
    Repo.delete_all(from p in "service_products", where: p.organization_id == ^org.id)

    Repo.delete_all(
      from p in "central_service_products", where: p.id in ^[ctx.central.id, ctx.unset.id]
    )

    Repo.delete_all("central_service_accounts")

    Repo.update_all(from(o in "organizations", where: o.id == ^org.id),
      set: [service_source_by_id: nil]
    )

    Repo.delete_all(from t in "users_tokens", where: t.user_id in ^users)
    Repo.delete_all(from u in "users", where: u.id in ^users)
    Repo.delete_all(from s in "stores", where: s.id in ^stores)
    Repo.delete_all(from o in "organizations", where: o.id == ^org.id)
  end

  defp top_up(ctx, amount) do
    attrs = %{"amount" => "#{amount}"}
    ServiceWallets.top_up(ctx.operator, ctx.org.id, attrs)
  end

  defp sell(ctx, cashier) do
    Services.record(cashier, ctx.product.id, %{
      "customer_ref" => "081234567890",
      "payment_method" => "cash",
      "amount_paid" => "12000"
    })
  end

  # All at once, each on its own connection.
  defp together(funs) do
    funs
    |> Enum.map(fn fun -> Task.async(fn -> committed(fun) end) end)
    |> Task.await_many(30_000)
  end

  # The balance and what the entries add up to: always the same.
  defp balance(ctx) do
    committed(fn ->
      balance = ServiceWallets.balance(ctx.org.id)
      entries = ServiceWallets.list_entries(ctx.org.id, limit: 100)
      sum = Enum.reduce(entries, Decimal.new(0), &Decimal.add(&1.amount, &2))
      assert Decimal.equal?(balance, sum)
      assert Decimal.equal?(balance, hd(entries).balance_after)
      Decimal.to_integer(balance)
    end)
  end

  test "two cashiers with a balance for one: one sells, the other is refused", ctx do
    StubClient.respond("topup", fn _body -> {:error, :timeout} end)
    committed(fn -> {:ok, _} = top_up(ctx, 10_400) end)

    results = together(for cashier <- ctx.cashiers, do: fn -> sell(ctx, cashier) end)

    assert [{:error, :insufficient_balance}, {:ok, _}] = Enum.sort(results)
    assert balance(ctx) == 0
  end

  test "the same failure answered several times at once gives the balance back once", ctx do
    StubClient.respond("topup", fn _body -> {:error, :timeout} end)

    {:ok, service} =
      committed(fn ->
        {:ok, _} = top_up(ctx, 10_400)
        sell(ctx, hd(ctx.cashiers))
      end)

    failed = %{status: :failed, message: "habis"}
    together(List.duplicate(fn -> Services.apply_result(service.id, failed) end, 4))

    assert balance(ctx) == 10_400
    assert committed(fn -> ServiceWallets.count_entries(ctx.org.id) end) == 3
  end

  test "the first sale of a product at the default margin, twice at once: one row", ctx do
    StubClient.respond("topup", fn _body -> {:error, :timeout} end)

    committed(fn ->
      {:ok, _} = top_up(ctx, 20_800)
      {:ok, _} = CentralServices.set_default_margin(ctx.operator, "1000")
    end)

    unset = %{ctx | product: %{id: "pusat-#{ctx.unset.id}"}}
    results = together(for cashier <- ctx.cashiers, do: fn -> sell(unset, cashier) end)

    assert [{:ok, one}, {:ok, two}] = results
    assert one.service_product_id == two.service_product_id
    assert balance(ctx) == 0

    rows =
      committed(fn ->
        Repo.all(
          from p in "service_products", where: p.central_product_id == ^ctx.unset.id, select: p.id
        )
      end)

    assert rows == [one.service_product_id]
  end

  test "one product's margin saved twice at once: both are answered", ctx do
    admin =
      committed(fn ->
        {:ok, admin} = Accounts.set_user_role(hd(ctx.cashiers), "admin")
        admin
      end)

    save = fn value ->
      margins = %{"margin_type" => "amount", "margin_value" => value, "price_rounding" => "0"}

      fn ->
        Repo.put_org_id(ctx.org.id)
        CentralCatalog.set_margins(admin, [ctx.unset.id], margins)
      end
    end

    assert together(Enum.map(~w(1000 2000 3000 4000), save)) == List.duplicate({:ok, 1}, 4)
  end

  test "a top-up beside two sales: nothing is lost", ctx do
    StubClient.respond("topup", fn _body -> {:error, :timeout} end)
    committed(fn -> {:ok, _} = top_up(ctx, 20_800) end)

    sales = for cashier <- ctx.cashiers, do: fn -> sell(ctx, cashier) end
    results = together([fn -> top_up(ctx, 5_000) end | sales])

    assert Enum.all?(results, &match?({:ok, _}, &1))
    assert balance(ctx) == 5_000
  end

  test "the very first entries of a wallet, at once", ctx do
    results = together(List.duplicate(fn -> top_up(ctx, 1_000) end, 3))
    assert Enum.all?(results, &match?({:ok, _}, &1))
    assert balance(ctx) == 3_000
  end

  # A service sold and settled, with the balance for just that one.
  defp settled(ctx, status) do
    StubClient.respond("topup", fn _body -> {:error, :timeout} end)

    committed(fn ->
      {:ok, _} = top_up(ctx, 10_400)
      {:ok, service} = sell(ctx, hd(ctx.cashiers))
      {:ok, service} = Services.apply_result(service.id, %{status: status, message: "uji"})
      service
    end)
  end

  defp correct(ctx, service, action),
    do: fn -> CentralDesk.act(ctx.operator, service.id, action, %{"reason" => "uji"}) end

  defp now(service), do: committed(fn -> Repo.get!(Services.Transaction, service.id) end)

  test "the operator corrects while SBI answers the same: given back once", ctx do
    service = settled(ctx, :success)
    answer = fn -> Services.apply_result(service.id, %{status: :failed, message: "uji"}) end
    together([correct(ctx, service, "correct_failed"), answer, answer])

    # The answer first means a review: the correction then waits for it.
    service = now(service)
    assert {service.status, balance(ctx)} in [{"failed", 10_400}, {"success", 0}]
    assert service.status == "failed" or service.review_reason
  end

  test "corrected to success while the cashier refunds: only one wins", ctx do
    service = settled(ctx, :failed)
    refund = fn -> Services.confirm_refund(service, hd(ctx.cashiers)) end
    results = together([correct(ctx, service, "correct_success"), refund])

    assert Enum.count(results, &match?({:ok, _}, &1)) == 1
    service = now(service)

    assert {service.status, is_nil(service.refunded_at), balance(ctx)} in [
             {"success", true, 0},
             {"failed", false, 10_400}
           ]
  end

  test "the same correction twice at once: done once", ctx do
    service = settled(ctx, :success)
    results = together(List.duplicate(correct(ctx, service, "correct_failed"), 3))

    assert [{:error, :changed}, {:error, :changed}, {:ok, _}] = Enum.sort(results)
    assert balance(ctx) == 10_400
    assert committed(fn -> ServiceWallets.count_entries(ctx.org.id) end) == 3
  end
end
