defmodule Zahlungs.ServicesCentralDeskTest do
  @moduledoc """
  The platform operator settling, correcting and reviewing central services
  (`Zahlungs.Services.CentralDesk`), and the organization's balance with it.
  """
  # Not async: the operator's products and account are the whole platform's.
  use Zahlungs.DataCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.CentralServicesFixtures
  import Zahlungs.ServicesFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{Accounts, CentralServices, Services, ServiceWallets, Shifts}
  alias Zahlungs.Services.{CentralCatalog, CentralDesk, Transaction}
  alias Zahlungs.Services.Provider.Sbi.StubClient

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

    %{
      operator: operator,
      org: org,
      admin: admin,
      product: product,
      cashier: user_on_shift_fixture()
    }
  end

  defp top_up(ctx, amount),
    do: {:ok, _} = ServiceWallets.top_up(ctx.operator, ctx.org.id, %{"amount" => "#{amount}"})

  defp balance(ctx), do: Decimal.to_integer(ServiceWallets.balance(ctx.org.id))

  # Sold for 12.000 at harga usaha 10.400, and still processing.
  defp sold(ctx) do
    StubClient.expect("topup", {:error, :timeout})

    {:ok, service} =
      Services.record(ctx.cashier, ctx.product.id, %{
        "customer_ref" => "081234567890",
        "payment_method" => "cash",
        "amount_paid" => "12000"
      })

    row(service)
  end

  defp sold(ctx, status) do
    service = sold(ctx)
    {:ok, _} = Services.apply_result(service.id, %{status: status, message: "kata SBI"})
    row(service)
  end

  defp aged(service, seconds) do
    old = NaiveDateTime.add(NaiveDateTime.utc_now(), -seconds) |> NaiveDateTime.truncate(:second)
    Repo.update_all(where(Transaction, id: ^service.id), set: [inserted_at: old])
    row(service)
  end

  defp row(%{id: id}) do
    Repo.one!(
      from t in Transaction,
        where: t.id == ^id,
        select_merge: %{provider_cost: t.provider_cost, provider_note: t.provider_note}
    )
  end

  # What the service's entries add up to: what it holds of the balance now.
  defp held(%{id: id}) do
    from(e in "service_wallet_entries",
      where: e.service_transaction_id == ^id,
      select: sum(e.amount)
    )
    |> Repo.one()
    |> Decimal.to_integer()
  end

  defp assert_state(ctx, service, status, balance) do
    service = row(service)
    assert service.status == status
    assert balance(ctx) == balance
    assert service.wallet_charged == (status != "failed")
    assert held(service) == if(status == "failed", do: 0, else: -10_400)
    service
  end

  defp same(decimal, number), do: Decimal.equal?(decimal, Decimal.new(number))

  defp act(ctx, service, action, attrs \\ %{}),
    do: CentralDesk.act(ctx.operator, service.id, action, attrs)

  describe "a correction" do
    test "of a success gives the balance back; the customer's money waits", ctx do
      top_up(ctx, 50_000)
      service = sold(ctx, :success)
      assert_state(ctx, service, "success", 39_600)
      assert CentralDesk.actions(service) == ["correct_failed"]
      ServiceWallets.subscribe(ctx.org.id)
      Services.subscribe(service.store_id)

      assert {:ok, _} = act(ctx, service, "correct_failed", %{"reason" => " tidak masuk "})
      service = assert_state(ctx, service, "failed", 50_000)
      assert Transaction.awaiting_refund?(service)
      assert [%{id: id}] = Services.list_refunds_due(store_scope())
      assert id == service.id
      assert service.correction_reason == "tidak masuk"
      assert service.corrected_by_id == ctx.operator.id
      org_id = ctx.org.id
      assert_received {:service_wallet_changed, ^org_id}
      assert_received {:service_changed, ^id}

      shift = Shifts.current_shift(ctx.cashier)
      assert same(Shifts.expected_cash(shift), 12_000)
      assert {:ok, _} = Services.confirm_refund(service, ctx.cashier)
      assert same(Shifts.expected_cash(shift), 0)
      assert balance(ctx) == 50_000
    end

    test "of a failure cuts it again, even below zero", ctx do
      top_up(ctx, 10_400)
      service = sold(ctx, :failed)

      {:ok, _} =
        ServiceWallets.correct(ctx.operator, ctx.org.id, %{"amount" => "-10400", "note" => "uji"})

      assert CentralDesk.actions(service) == ["correct_success"]
      attrs = %{"reason" => "ternyata masuk", "token_sn" => " 123 "}
      assert {:ok, _} = act(ctx, service, "correct_success", attrs)
      service = assert_state(ctx, service, "success", -10_400)
      assert service.token_sn == "123"
    end

    test "isn't there once the money was handed back", ctx do
      top_up(ctx, 10_400)
      service = sold(ctx, :failed)
      {:ok, _} = Services.confirm_refund(service, ctx.cashier)
      service = row(service)

      assert CentralDesk.actions(service) == []
      assert act(ctx, service, "correct_success", %{"reason" => "uji"}) == {:error, :changed}
      assert_state(ctx, service, "failed", 10_400)
    end
  end

  describe "a review" do
    setup ctx do
      top_up(ctx, 50_000)
      :ok
    end

    test "of a success: refund it, or keep it", ctx do
      [refund, keep] = [sold(ctx, :success), sold(ctx, :success)]
      for s <- [refund, keep], do: {:ok, _} = Services.apply_result(s.id, %{status: :refunded})
      assert CentralDesk.actions(row(refund)) == ["refund", "keep"]
      assert act(ctx, refund, "correct_failed", %{"reason" => "uji"}) == {:error, :changed}

      assert {:ok, _} = act(ctx, refund, "refund")
      refund = assert_state(ctx, refund, "failed", 39_600)
      assert {refund.review_reason, refund.reviewed_by_id} == {nil, ctx.operator.id}

      assert {:ok, _} = act(ctx, keep, "keep")
      keep = assert_state(ctx, keep, "success", 39_600)
      assert {keep.review_reason, keep.reviewed_by_id} == {nil, ctx.operator.id}
    end

    test "of a failure: accept it; once refunded only keep it", ctx do
      [accept, refunded] = [sold(ctx, :failed), sold(ctx, :failed)]
      {:ok, _} = Services.confirm_refund(refunded, ctx.cashier)
      for s <- [accept, refunded], do: {:ok, _} = Services.apply_result(s.id, %{status: :success})
      assert CentralDesk.actions(row(accept)) == ["accept", "keep"]
      assert CentralDesk.actions(row(refunded)) == ["keep"]

      assert {:ok, _} = act(ctx, accept, "accept")
      assert_state(ctx, accept, "success", 39_600)

      assert act(ctx, refunded, "accept") == {:error, :changed}
      assert {:ok, _} = act(ctx, refunded, "keep")
      assert row(refunded).review_reason == nil
      assert_state(ctx, refunded, "failed", 39_600)
    end
  end

  describe "a mark by hand" do
    setup ctx do
      top_up(ctx, 50_000)
      :ok
    end

    test "only from 10 minutes", ctx do
      service = ctx |> sold() |> aged(595)
      assert CentralDesk.actions(service) == []
      assert act(ctx, service, "mark_success") == {:error, :changed}

      service = aged(service, 600)
      assert CentralDesk.actions(service) == ["mark_success", "mark_failed"]
      assert {:ok, _} = act(ctx, service, "mark_success", %{"token_sn" => "123"})
      service = assert_state(ctx, service, "success", 39_600)
      assert {service.token_sn, service.resolved_by_id} == {"123", ctx.operator.id}
      assert service.corrected_at == nil

      failed = ctx |> sold() |> aged(600)
      assert {:ok, _} = act(ctx, failed, "mark_failed", %{"reason" => "tidak ada di SBI"})
      failed = assert_state(ctx, failed, "failed", 39_600)

      assert {failed.failure_reason, failed.resolved_by_id} ==
               {"tidak ada di SBI", ctx.operator.id}

      assert Transaction.awaiting_refund?(failed)
    end

    test "is put to review by a contradicting answer, whose cost is kept", ctx do
      service = ctx |> sold() |> aged(600)
      {:ok, _} = act(ctx, service, "mark_failed", %{"reason" => "uji"})

      late = %{status: :success, token_sn: "9", actual_cost: Decimal.new(10_150)}
      {:ok, _} = Services.apply_result(service.id, late)
      service = assert_state(ctx, service, "failed", 50_000)
      assert service.review_reason
      assert same(service.provider_cost, 10_150)

      assert {:ok, _} = act(ctx, service, "accept")
      assert_state(ctx, service, "success", 39_600)
    end
  end

  test "reasons and SN are checked", ctx do
    top_up(ctx, 50_000)
    waiting = ctx |> sold() |> aged(600)
    done = sold(ctx, :success)

    for {service, action} <- [{waiting, "mark_failed"}, {done, "correct_failed"}],
        reason <- [nil, "  ", String.duplicate("a", 201)] do
      assert act(ctx, service, action, %{"reason" => reason}) == {:error, :reason_required}
    end

    long = %{"token_sn" => String.duplicate("1", 65)}
    assert act(ctx, waiting, "mark_success", long) == {:error, :invalid_token_sn}
    assert act(ctx, waiting, "apa saja") == {:error, :changed}
    assert_state(ctx, waiting, "processing", 29_200)
  end

  test "is only for a superadmin by the database, and only for central services", ctx do
    top_up(ctx, 50_000)
    service = sold(ctx, :success)
    attrs = %{"reason" => "uji"}
    former = superadmin_fixture()
    Repo.update_all(from(u in "users", where: u.id == ^former.id), set: [role: "cashier"])

    for user <- [ctx.admin, ctx.cashier, former] do
      refused = {:error, :not_platform_admin}
      assert CentralDesk.act(user, service.id, "correct_failed", attrs) == refused
      assert CentralDesk.get(user, service.id) == refused
      assert CentralDesk.effect(user, service, "correct_failed") == refused
    end

    assert Services.correct_status(ctx.admin, service, "failed", "uji") == {:error, :central}
    assert_state(ctx, service, "success", 39_600)

    {:ok, _} = CentralServices.set_source(ctx.operator, ctx.org.id, "own")
    assign_account(default_store(), api_account_fixture())
    own = service_fixture(ctx.cashier, service_product_fixture(%{provider_code: "X"}))
    assert CentralDesk.get(ctx.operator, own.id) == {:error, :not_found}
    assert act(ctx, own, "correct_failed", attrs) == {:error, :not_found}

    for id <- ["abc", nil, 0, "99999999999999999999"] do
      assert act(ctx, %{id: id}, "correct_failed", attrs) == {:error, :not_found}
    end
  end

  test "works for an organization back on its own account, and a suspended one", ctx do
    top_up(ctx, 50_000)
    [first, second] = [sold(ctx, :success), sold(ctx, :success)]
    {:ok, _} = CentralServices.set_source(ctx.operator, ctx.org.id, "own")
    assert {:ok, _} = act(ctx, first, "correct_failed", %{"reason" => "uji"})
    assert_state(ctx, first, "failed", 39_600)

    Repo.update_all(from(o in "organizations", where: o.id == ^ctx.org.id),
      set: [status: "suspended"]
    )

    assert {:ok, _} = act(ctx, second, "correct_failed", %{"reason" => "uji"})
    assert_state(ctx, second, "failed", 50_000)
  end

  test "the effect is what the popup tells, before anything changes", ctx do
    top_up(ctx, 20_800)
    done = sold(ctx, :success)
    failed = sold(ctx, :failed)
    waiting = ctx |> sold() |> aged(600)
    assert balance(ctx) == 0

    assert {:ok, effect} = CentralDesk.effect(ctx.operator, done, "correct_failed")
    assert %{wallet: :returned, refund?: true} = effect
    assert same(effect.amount, 10_400)
    assert same(effect.balance_after, 10_400)

    assert {:ok, effect} = CentralDesk.effect(ctx.operator, failed, "correct_success")
    assert %{wallet: :cut, refund?: false} = effect
    assert same(effect.balance_after, -10_400)

    for {service, action} <- [{waiting, "mark_success"}, {done, "keep"}] do
      assert {:ok, effect} = CentralDesk.effect(ctx.operator, service, action)
      assert %{wallet: :none, refund?: false} = effect
      assert same(effect.balance_after, 0)
    end
  end

  # The service as if another organization had sold it.
  defp of_another(service, name) do
    org = organization_fixture(%{name: name})
    store = in_org(org, fn -> store_fixture() end)
    Repo.update_all(where(Transaction, id: ^service.id), set: [store_id: store.id])
    org
  end

  defp ids({:ok, services}), do: Enum.map(services, & &1.id)

  test "attention: reviews first, then the longest waiting; never own services", ctx do
    top_up(ctx, 100_000)
    now = NaiveDateTime.utc_now()
    young = ctx |> sold() |> aged(540)
    late = ctx |> sold() |> aged(700)
    later = ctx |> sold() |> aged(900)
    held = sold(ctx, :success)
    {:ok, _} = Services.apply_result(held.id, %{status: :refunded, message: "kata SBI"})
    of_another(late, "Kedai Contoh")

    own = ctx |> sold() |> aged(900)
    Repo.update_all(where(Transaction, id: ^own.id), set: [source: "own"])

    # The database may hold real ones: only this test's are looked at.
    mine = [young.id, late.id, later.id, held.id, own.id]
    found = ctx.operator |> CentralDesk.attention(now) |> ids()
    assert Enum.filter(found, &(&1 in mine)) == [held.id, later.id, late.id]
    assert CentralDesk.count_attention(ctx.operator, now) == {:ok, length(found)}

    {:ok, services} = CentralDesk.attention(ctx.operator, now)
    assert Enum.find(services, &(&1.id == late.id)).store.organization.name == "Kedai Contoh"
    assert Enum.find(services, &(&1.id == held.id)).provider_note == "kata SBI"
  end

  test "the list filters by day, organization, status, number and code", ctx do
    top_up(ctx, 100_000)
    [first, second, other] = [sold(ctx, :success), sold(ctx, :failed), sold(ctx, :success)]
    old = aged(sold(ctx, :success), 3 * 86_400)
    another = of_another(other, "Kedai Contoh")
    today = Zahlungs.LocalTime.today()
    list = fn opts -> ids(CentralDesk.list(ctx.operator, opts)) end
    here = [organization_id: ctx.org.id]

    assert list.(here) == [second.id, first.id, old.id]
    assert list.(here ++ [date_from: today, date_to: today]) == [second.id, first.id]
    assert list.(organization_id: another.id) == [other.id]
    assert list.(here ++ [status: "failed"]) == [second.id]
    assert list.(here ++ [search: first.code]) == [first.id]
    assert list.(here ++ [search: "0812-3456", limit: 1, offset: 1]) == [first.id]
    assert list.(here ++ [search: "%"]) == []
    assert CentralDesk.count(ctx.operator, here ++ [limit: 1]) == {:ok, 3}

    assert {:ok, organizations} = CentralDesk.organizations(ctx.operator)
    assert {"Kedai Contoh", another.id} in organizations
    assert {ctx.org.name, ctx.org.id} in organizations
  end

  describe "asking SBI again" do
    test "settles through apply_result, sends nothing, and stays outside any organization",
         ctx do
      top_up(ctx, 10_400)
      service = sold(ctx)
      Repo.put_org_id(nil)

      answer = %{"status" => 11, "msg" => "GAGAL, RC:96. habis"}
      ok = {:ok, 200, %{"status" => "success", "code" => 200, "data" => answer}}
      StubClient.expect("status", ok)
      assert {:ok, %{status: "failed"} = asked} = CentralDesk.recheck(ctx.operator, service.id)
      assert asked.provider_note =~ "habis"
      assert Repo.get_org_id() == nil
      assert balance(ctx) == 10_400
      assert Enum.map(StubClient.requests(), &elem(&1, 0)) == ["topup", "status"]
    end

    test "never sends one that wasn't sent", ctx do
      top_up(ctx, 10_400)
      service = sold(ctx)
      Repo.update_all(where(Transaction, id: ^service.id), set: [sent_at: nil])
      assert CentralDesk.recheck(ctx.operator, service.id) == {:error, :not_sent}
      assert length(StubClient.requests()) == 1
    end
  end

  test "a central change reaches the operator, an own one doesn't", ctx do
    top_up(ctx, 50_000)
    CentralDesk.subscribe()
    id = sold(ctx, :success).id
    assert_received {:service_changed, ^id}

    own = sold(ctx)

    Repo.update_all(where(Transaction, id: ^own.id),
      set: [source: "own", deposit_account_id: nil]
    )

    own_id = own.id
    # Said while it was still a central one.
    assert_received {:service_changed, ^own_id}
    {:ok, _} = Services.apply_result(own_id, %{status: :success})
    refute_received {:service_changed, ^own_id}
  end

  test "an organization's admin reads nothing", ctx do
    refused = {:error, :not_platform_admin}
    assert CentralDesk.attention(ctx.admin) == refused
    assert CentralDesk.count_attention(ctx.admin) == refused
    assert CentralDesk.list(ctx.admin, []) == refused
    assert CentralDesk.count(ctx.admin, []) == refused
    assert CentralDesk.organizations(ctx.admin) == refused
    assert CentralDesk.recheck(ctx.admin, 1) == refused
  end

  describe "reconciling a day" do
    setup ctx do
      top_up(ctx, 200_000)
      %{today: Zahlungs.LocalTime.today()}
    end

    # SBI's history of the day, one page. `status` 1 done, 11 failed, else pending.
    defp history(rows) do
      StubClient.respond("history", fn %{"page" => 1} ->
        {:ok, 200, %{"data" => %{"data" => rows, "meta" => %{"last_page" => 1}}}}
      end)
    end

    defp there(ref, status, cost \\ 10_150) do
      %{
        "ref_1" => ref,
        "status" => status,
        "total_payment" => cost,
        "msg" => "SN:1.",
        "product_code" => "T10",
        "customer_id" => "081234567890",
        "created_at" => "#{Zahlungs.LocalTime.today()} 10:00:00"
      }
    end

    defp charged(service, cost) do
      Repo.update_all(where(Transaction, id: ^service.id), set: [provider_cost: cost])
      service
    end

    defp kinds(rows), do: Map.new(rows, &{&1.ref, &1.kind})

    test "each service of every organization is in one kind", ctx do
      follow = sold(ctx)
      conflict = sold(ctx, :success)
      pending = sold(ctx, :failed)
      ours_only = sold(ctx, :success)
      cost_diff = ctx |> sold(:success) |> charged(10_150)
      matched = ctx |> sold(:success) |> charged(10_150)
      another = of_another(matched, "Kedai Contoh")

      history([
        there(follow.ref_id, 1),
        there(conflict.ref_id, 11),
        there(pending.ref_id, 2),
        there(cost_diff.ref_id, 1, 10_200),
        there(matched.ref_id, 1),
        there("ZTIDAKDIKENAL", 1, 5_000)
      ])

      assert {:ok, report} = CentralDesk.reconcile(ctx.operator, ctx.today)

      assert kinds(report.rows) == %{
               follow.ref_id => :follow,
               conflict.ref_id => :conflict,
               pending.ref_id => :pending_there,
               ours_only.ref_id => :ours_only,
               cost_diff.ref_id => :cost_diff,
               matched.ref_id => :matched,
               "ZTIDAKDIKENAL" => :theirs_only
             }

      # Against the operator's cost, not harga usaha (10.400).
      assert same(report.summary.cost_difference, 50)
      assert same(report.summary.theirs_only_total, 5_000)
      row = Enum.find(report.rows, &(&1.ref == matched.ref_id))
      assert row.ours.store.organization.name == another.name
      assert same(row.our_cost, 10_150)
    end

    test "a cost that differs is put right by asking SBI, not the balance", ctx do
      service = sold(ctx, :success)
      history([there(service.ref_id, 1, 10_200)])
      {:ok, %{rows: [row]}} = CentralDesk.reconcile(ctx.operator, ctx.today)
      assert row.kind == :cost_diff

      answer = %{"status" => 1, "total_payment" => "10200", "msg" => "SN:1."}
      ok = {:ok, 200, %{"status" => "success", "code" => 200, "data" => answer}}
      StubClient.expect("status", ok)
      assert {:ok, %{kind: :matched}} = CentralDesk.recheck_row(ctx.operator, row)
      service = assert_state(ctx, service, "success", 189_600)
      assert same(service.provider_cost, 10_200)
      assert same(service.cost, 10_400)
    end

    test "a cost never recorded is a difference of unknown size", ctx do
      service = ctx |> sold(:success) |> charged(nil)
      history([there(service.ref_id, 1)])
      {:ok, %{rows: [row], summary: summary}} = CentralDesk.reconcile(ctx.operator, ctx.today)
      assert {row.kind, row.our_cost} == {:cost_diff, nil}
      assert same(summary.cost_difference, 0)
    end

    test "a ref of an organization's own account is named, and isn't money astray", ctx do
      own = sold(ctx, :success)
      Repo.update_all(where(Transaction, id: ^own.id), set: [source: "own"])
      history([there(own.ref_id, 1)])

      {:ok, %{rows: [row], summary: summary}} = CentralDesk.reconcile(ctx.operator, ctx.today)
      assert {row.kind, row.ours, row.ref} == {:own_account, nil, own.ref_id}
      assert summary.counts.own_account == 1
      assert same(summary.theirs_only_total, 0)
    end

    test "is refused before SBI is asked, and never half read", ctx do
      tomorrow = Date.add(ctx.today, 1)
      assert CentralDesk.reconcile(ctx.operator, tomorrow) == {:error, :future_date}
      assert CentralDesk.reconcile(ctx.admin, ctx.today) == {:error, :not_platform_admin}

      Repo.delete_all("central_service_accounts")
      assert CentralDesk.reconcile(ctx.operator, ctx.today) == {:error, :no_account}
      assert StubClient.requests() == []
      central_account_fixture(ctx.operator)

      StubClient.respond("history", fn
        %{"page" => 1} -> {:ok, 200, %{"data" => %{"data" => [], "meta" => %{"last_page" => 2}}}}
        _second -> {:error, :timeout}
      end)

      assert CentralDesk.reconcile(ctx.operator, ctx.today) == {:error, :unavailable}
    end

    test "a row asked again is settled, with the balance, and nothing is sent", ctx do
      service = sold(ctx)
      history([there(service.ref_id, 11)])
      {:ok, %{rows: [row]}} = CentralDesk.reconcile(ctx.operator, ctx.today)
      assert row.kind == :follow

      answer = %{"status" => 11, "msg" => "GAGAL, RC:96. habis"}
      ok = {:ok, 200, %{"status" => "success", "code" => 200, "data" => answer}}
      StubClient.expect("status", ok)
      assert {:ok, %{kind: :matched}} = CentralDesk.recheck_row(ctx.operator, row)
      assert_state(ctx, service, "failed", 200_000)
      sent = for {"topup", _, _} = request <- StubClient.requests(), do: request
      assert length(sent) == 1
      assert CentralDesk.recheck_row(ctx.admin, row) == {:error, :not_platform_admin}
    end
  end

  describe "after the review" do
    test "a token that comes after a blank mark is kept, never one overwritten", ctx do
      top_up(ctx, 50_000)
      service = ctx |> sold() |> aged(600)
      {:ok, _} = act(ctx, service, "mark_success")
      Services.subscribe(service.store_id)
      id = service.id

      answer = %{status: :success, token_sn: "1234", provider_ref: "S1"}
      assert {:ok, %Transaction{}} = Services.apply_result(id, answer)
      service = assert_state(ctx, service, "success", 39_600)
      assert {service.token_sn, service.provider_ref} == {"1234", "S1"}
      assert_received {:service_changed, ^id}

      assert Services.apply_result(id, %{answer | token_sn: "9999"}) == {:ok, :already_final}
      assert row(service).token_sn == "1234"
      refute_received {:service_changed, ^id}
    end

    test "an action decided on another state than the one seen does nothing", ctx do
      top_up(ctx, 50_000)
      service = sold(ctx, :success)
      {:ok, _} = Services.apply_result(service.id, %{status: :refunded})
      {:ok, seen} = CentralDesk.get(ctx.operator, service.id)
      {:ok, _} = act(ctx, service, "refund")
      {:ok, _} = Services.apply_result(service.id, %{status: :success})

      assert "keep" in CentralDesk.actions(row(service))
      assert CentralDesk.act(ctx.operator, seen.id, "keep", %{}, seen) == {:error, :changed}
      assert row(service).review_reason

      unsent = ctx |> sold() |> aged(600)
      Repo.update_all(where(Transaction, id: ^unsent.id), set: [sent_at: nil])
      {:ok, seen} = CentralDesk.get(ctx.operator, unsent.id)
      at = ~N[2026-12-23 00:00:00]
      Repo.update_all(where(Transaction, id: ^unsent.id), set: [sent_at: at])
      refused = CentralDesk.act(ctx.operator, seen.id, "mark_success", %{}, seen)
      assert refused == {:error, :changed}
    end

    test "SBI's word without a cost leaves the difference, outside any organization", ctx do
      top_up(ctx, 50_000)
      service = sold(ctx, :success)
      history([there(service.ref_id, 1, 10_200)])
      Repo.put_org_id(nil)
      {:ok, %{rows: [row]}} = CentralDesk.reconcile(ctx.operator, Zahlungs.LocalTime.today())

      answer = %{"status" => 1, "msg" => "SUKSES"}
      ok = {:ok, 200, %{"status" => "success", "code" => 200, "data" => answer}}
      StubClient.expect("status", ok)
      assert {:ok, %{kind: :cost_diff}} = CentralDesk.recheck_row(ctx.operator, row)
      assert Repo.get_org_id() == nil
    end

    test "on a closed shift the money stays counted there and leaves another drawer", ctx do
      top_up(ctx, 50_000)
      service = sold(ctx, :success)
      shift = Shifts.current_shift(ctx.cashier)
      {:ok, closed} = Shifts.close_shift(shift, Decimal.new(12_000))
      expected = Shifts.expected_cash(closed)

      {:ok, _} = act(ctx, service, "correct_failed", %{"reason" => "uji"})
      service = assert_state(ctx, service, "failed", 50_000)
      assert service.failed_after_shift_close
      assert Decimal.equal?(Shifts.expected_cash(closed), expected)

      colleague = user_on_shift_fixture()
      later = Shifts.current_shift(colleague)
      before = Shifts.expected_cash(later)
      assert {:ok, _} = Services.confirm_refund(service, colleague)
      assert Decimal.equal?(Shifts.expected_cash(closed), expected)
      assert same(Decimal.sub(before, Shifts.expected_cash(later)), 12_000)
    end
  end
end
