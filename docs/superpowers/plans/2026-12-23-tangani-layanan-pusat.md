# Menangani layanan pusat (tahap 3b) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The platform operator sees, settles, corrects, reviews and reconciles every central service from `/platform/services`, with each organization's prepaid balance following exactly once.

**Architecture:** The rules that turn a service's status round move out of `Zahlungs.Services` into `Zahlungs.Services.Settling` (returns changesets, decides nothing about who may). `Services` keeps the organization's functions and their `:central` refusals; the new `Zahlungs.Services.CentralDesk` is the operator's only door and calls `ServiceWallets.follow/2` last in the same transaction. `Services.Reconciliation` takes either one deposit account or all central services. Two new LiveViews share one popup module.

**Tech Stack:** Elixir, Phoenix LiveView 1.2, Ecto/MyXQL, existing MD3 components. No new dependency, no migration.

**Spec:** `docs/superpowers/specs/2026-12-23-tangani-layanan-pusat-design.md`

## Global Constraints

- Branch `feat/tangani-layanan-pusat`. Commits `type(tangani-layanan-pusat): subject` + the Co-Authored-By line. No merge or push.
- UI text Indonesian; code, comments, commits English. Made-up test data only.
- Tests never call SBI (`Sbi.StubClient`). Tests touching central tables or the wallet are `async: false` and run in one group. `services_central_concurrency_test.exs` runs alone.
- Existing service tests pass unchanged.
- `provider_cost` and `provider_note` are selected only by `CentralDesk` and `Reconciliation`'s central branch.
- Every `CentralDesk` function takes the acting user first and returns `{:error, :not_platform_admin}` for anyone who isn't superadmin **in the database**; it touches only `source == "central"`, else `{:error, :not_found}`.
- Lock order: service row, wallet last; writes run in `Repo.retry_transaction/1`; announcements after the commit.
- Nothing on these pages sends a payment.
- Reasons: trimmed, 1–200 characters. SN: optional, at most 64. Waiting too long = `Services.awaiting_too_long?/2` (10 minutes).

## Review Focus

- The popup is open while the cashier refunds, or SBI answers: confirming changes nothing and says "Status transaksi sudah berubah." (Task 1, Task 3)
- The operator's LiveView process is left inside an organization after a recheck, so the next page reads that organization only: the current organization is restored. (Task 2)
- SBI's words, the operator's cost or name reach the organization's history, balance page or receipt. (Task 3)
- An organization that has since gone back to its own account, or is suspended: everything still works. (Task 1)
- The same SBI account used by an organization directly: its rows are "Lewat akun usaha", not money without a transaction. (Task 4)

## File Structure

| File | Responsibility |
|---|---|
| Create `lib/zahlungs/services/settling.ex` | The changes of a review, correction or mark, as changesets |
| Create `lib/zahlungs/services/central_desk.ex` | The operator's door: lists, actions, recheck, reconciliation |
| Modify `lib/zahlungs/services.ex` | Uses `Settling`; broadcasts central changes; cost of a late success |
| Modify `lib/zahlungs/services/reconciliation.ex` | Central branch, `our_cost`, kind `:own_account` |
| Create `lib/zahlungs_web/components/central_action.ex` | Popup, its state and its messages, for both pages |
| Create `lib/zahlungs_web/components/reconcile_rows.ex` | Chips and rows shared by both reconcile pages |
| Create `lib/zahlungs_web/live/platform_live/central_transactions.ex` | Perlu ditangani, Semua |
| Create `lib/zahlungs_web/live/platform_live/central_reconcile.ex` | Rekonsiliasi SBI |
| Modify `central_services.ex` (page), `service_live/history.ex`, `deposit_live/reconcile.ex`, `router.ex` | Button, corrector's name, shared rows, routes |

---

### Task 1: The operator's actions and the balance

**Files:** Create `settling.ex`, `central_desk.ex`; modify `services.ex`. Tests: create `test/zahlungs/services_central_desk_test.exs`; extend `test/zahlungs/services_central_concurrency_test.exs`.

**Interfaces:**
- Produces `Settling.review(transaction, user, :keep | :refund | :success)`, `Settling.correct(transaction, user, "failed" | "success", reason, token_sn)`, `Settling.mark(transaction, user, attrs)`, `Settling.reason(text)`, `Settling.token_sn(text)`: each `{:ok, changeset | value} | {:error, reason}` with the reasons `Services` returns today.
- Produces `CentralDesk.actions(transaction) :: [action]`, where action is `"refund" | "accept" | "keep" | "mark_success" | "mark_failed" | "correct_failed" | "correct_success"`.
- Produces `CentralDesk.act(operator, id, action, attrs \\ %{}) :: {:ok, transaction} | {:error, :not_platform_admin | :not_found | :changed | :reason_required | :invalid_token_sn}`; attrs `"reason"`, `"token_sn"`. `:changed` = the action isn't in `actions/1` of the locked row.
- Produces `CentralDesk.get(operator, id) :: {:ok, transaction}`, with `store: :organization`, `provider_cost`, `provider_note`.
- Produces `CentralDesk.effect(operator, transaction, action) :: {:ok, %{wallet: :returned | :cut | :none, amount: Decimal, balance_after: Decimal, refund?: boolean}}`.

`actions/1`:

| Row | Actions |
|---|---|
| review, `success` | `refund`, `keep` |
| review, `failed`, not refunded | `accept`, `keep` |
| review, `failed`, refunded | `keep` |
| `processing`, 10 minutes or more | `mark_success`, `mark_failed` |
| `success` | `correct_failed` |
| `failed`, awaiting refund | `correct_success` |
| anything else | none |

- [ ] **Step 1: Write the failing tests** in `services_central_desk_test.exs` (setup as `services_central_test.exs`: harga usaha 10.400, price 12.000; age a service with `Repo.update_all` on `inserted_at`). After every action assert status, balance, `wallet_charged`, and that the service's wallet entries sum to `-10_400` or `0`.
  - `"a success corrected to failed gives the balance back; the customer's money waits"`: 50.000 → 39.600 → 50.000; `Transaction.awaiting_refund?/1`; in `Services.list_refunds_due/1`; `correction_reason`, `corrected_by_id == operator.id`; `Shifts.expected_cash/1` unchanged until `confirm_refund/2`, then 12.000 less.
  - `"a failure corrected to success is cut again, even below zero"`: balance 0 after a correction → `-10_400`; SN stored.
  - `"money already handed back: no action, and nothing changes"`: `actions/1 == []`; `act(…, "correct_success", …) == {:error, :changed}`.
  - `"a review: refund, accept, keep"`: one service each, by contradicting `apply_result/2`; `review_reason` nil, `reviewed_by_id` set; keep leaves the balance; refunded failure offers only `keep`.
  - `"a mark by hand only from 10 minutes"`: at 9:59 `[]` and `:changed`; at 10:00 both marks; success leaves the balance at 39.600, failed returns it, `resolved_by_id` set.
  - `"after a mark, SBI's contradicting answer goes to review"`: mark failed, then `apply_result` success with `actual_cost: 10_150` → status still failed, `review_reason` set, `provider_cost` 10.150; then `accept` → success, balance cut once.
  - `"reasons and SN are checked"`: blank and 201 characters → `:reason_required` for `mark_failed`, `correct_*`; SN of 65 → `:invalid_token_sn`.
  - `"only a superadmin by the database, only central services"`: admin, cashier, and a superadmin struct whose row was changed to `cashier` → `:not_platform_admin`; an own service → `:not_found`.
  - `"an organization back on its own account, and a suspended one"`: both corrected as usual.
  - `"effect says what the popup shows"`: `correct_failed` → `:returned`, 10.400, `refund?: true`; `correct_success` at balance 0 → `:cut`, `balance_after` −10.400; `mark_success` and `keep` → `:none`.
  - `"an organization still can't"`: `Services.correct_status/5`, `resolve_review/3`, `mark_failed/3` → `{:error, :central}`.
- [ ] **Step 2: Run** `mix test test/zahlungs/services_central_desk_test.exs`. Expected: FAIL, `CentralDesk` undefined.
- [ ] **Step 3: Extract `Settling`** from `review/3`, `correct/5`, `apply_mark/3`, `fail_changes/2`, `succeed_changes/0`, `reviewed/2`, `corrected/4`, `correction_reason/1`, `correction_token_sn/1`, returning changesets; who may, and `:central`, stay in `Services`. Run `mix test test/zahlungs/services_review_test.exs test/zahlungs/services_central_test.exs` and every test file matching `grep -lE "correct_status|resolve_review|mark_failed" -r test`. Expected: PASS, unchanged.
- [ ] **Step 4: Implement `CentralDesk`** `actions/1`, `get/2`, `act/4`, `effect/3`. `act/4`: check the role, check reason and SN, then in `Repo.retry_transaction/1` lock the row, require `source == "central"` and the action in `actions/1`, update, `ServiceWallets.follow/2`; after the commit broadcast the service and announce the wallet. A mark to failed uses the same changes as a correction to failed (`failed_after_shift_close` included), without the `corrected_*` fields.
- [ ] **Step 5: Late success keeps its cost:** in `Services.hold_contradiction/2`, a central failure answered `:success` also stores `provider_cost` from `actual_cost` when given.
- [ ] **Step 6: Run** the file again. Expected: PASS.
- [ ] **Step 7: Concurrency tests** (each runs `together`, then `balance(ctx)`):
  - `"the operator corrects while SBI answers"`: a success; `correct_failed` beside `apply_result` failed → status failed, balance back once.
  - `"corrected to success while the cashier refunds: only one wins"`: a failure; `correct_success` beside `confirm_refund` → exactly one `{:ok, _}`; success with 10.400 cut, or refunded with nothing cut.
  - `"the same correction twice at once"`: one `{:ok, _}`, one `{:error, :changed}`; one return.
  Run `mix test test/zahlungs/services_central_concurrency_test.exs` alone, three times. Expected: 7 tests, 0 failures each time.
- [ ] **Step 8: Commit** `feat(tangani-layanan-pusat): the operator settles central services, the balance follows`.

### Task 2: What needs attention, the whole list, asking SBI again

**Files:** Modify `central_desk.ex`, `services.ex`. Test: `services_central_desk_test.exs`.

**Interfaces:**
- Consumes Task 1.
- Produces `CentralDesk.attention(operator, now \\ utc_now) :: {:ok, [transaction]}`, `count_attention(operator, now \\ utc_now) :: {:ok, integer}`.
- Produces `CentralDesk.list(operator, opts)` and `count(operator, opts)`: `{:ok, _}`; opts `:date_from`, `:date_to`, `:organization_id`, `:status`, `:search`, `:limit`, `:offset`.
- Produces `CentralDesk.organizations(operator) :: {:ok, [{name, id}]}`: those with a central service, by name.
- Produces `CentralDesk.recheck(operator, id) :: {:ok, transaction} | {:error, :not_platform_admin | :not_found | :not_sent}`.
- Produces `CentralDesk.subscribe/0` → `{:service_changed, id}` for every central service's change.

- [ ] **Step 1: Write the failing tests**
  - `"attention: reviews first, then the longest waiting; not own services"`, over two organizations; a service of 9 minutes is absent; the count equals the length.
  - `"the list filters by day, organization, status, number and code"`, newest first, limit and offset; `%` in the search is text; rows carry `store.organization.name`, `provider_cost`, `provider_note`.
  - `"recheck asks and never sends"`: pending service, stub `status` success → success, `StubClient.requests/0` has no second `topup`; an unsent one → `:not_sent` and no request.
  - `"recheck leaves the process in the organization it was in"`: `Repo.put_org_id(nil)`, recheck, `Repo.get_org_id() == nil`.
  - `"a central change reaches the operator, an own one doesn't"`.
  - `"every reader refuses an admin"`.
- [ ] **Step 2: Run.** Expected: FAIL, undefined functions.
- [ ] **Step 3: Implement.** Days are WIB (`LocalTime.day_range/2`). Share the search with `Services` rather than copying it. `recheck/2` uses the same provider question and `apply_result/2` as `recheck_row/2`, and restores the organization in an `after`. `Services.broadcast/1` also sends to `"services:central"` for a central service.
- [ ] **Step 4: Run** the file and `services_central_test.exs`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(tangani-layanan-pusat): lists of central services and asking SBI again`.

### Task 3: The Transaksi page and what the organization reads

**Files:** Create `central_action.ex`, `central_transactions.ex`; modify the router, `platform_live/central_services.ex`, `service_live/history.ex`. Tests: create `test/zahlungs_web/live/platform_live/central_transactions_test.exs`; extend `service_live_central_test.exs`.

**Interfaces:**
- Consumes `CentralDesk.*`.
- Produces `CentralAction.init(socket)`, `open(socket, id, action)`, `close(socket)`, `confirm(socket, params) :: {:done, transaction, socket} | {:stay, socket}`, component `popup/1`, `button_label/1`. State is one assign, `:acting` (nil or a map).
- Route `live "/services/transactions", PlatformLive.CentralTransactions, :index`, above `/services/:id/edit`; `?bagian=semua` opens Semua.

Labels: `refund` "Jadikan gagal", `accept` "Jadikan berhasil", `keep` "Biarkan berhasil" / "Biarkan gagal", `mark_success` "Tandai berhasil", `mark_failed` "Tandai gagal", `correct_*` "Koreksi status". Money lines in the popup: "Saldo usaha Rp X kembali ke NAMA. Uang pelanggan Rp Y menunggu dikembalikan kasir." · "Saldo usaha NAMA dipotong Rp X lagi." plus "Saldonya menjadi −Rp Z." when below zero · "Saldo usaha tidak berubah." The reason field's supporting text: "Terlihat oleh usaha".

- [ ] **Step 1: Write the failing tests**
  - `"lists what needs a hand, with the two buttons of each kind"`: organization, product, number, "Bertentangan", "Terlalu lama"; SBI's words; empty: "Tidak ada yang perlu ditangani."
  - `"asks first: the popup names the organization and the money"`; nothing changed until confirm; a second confirm does nothing.
  - `"a missing reason keeps the popup and what was typed"`.
  - `"changed meanwhile: closes and says so"`: refund between open and confirm → "Status transaksi sudah berubah."
  - `"Semua filters and pages; an unknown id, action or page is ignored"`: `"id" => "abc"`, `"action" => "x"`, page past the end.
  - `"Cek status SBI answers in place"`; an unsent service has no such button.
  - `"refreshes on a change and each minute"`: `LiveDriver.info/2` with `{:service_changed, id}` and `:tick`.
  - `"only a superadmin opens it"`: `get/2` as admin and guest is redirected.
  - `"Layanan pusat shows how many wait"`: "Transaksi (2)"; no number at 0.
  - In `service_live_central_test.exs`, `"a correction is by pengelola Zahlungs, without a name"`: the history has "Dikoreksi pengelola Zahlungs" and the reason; not the operator's name or email, `provider_cost` or `provider_note`; the same for `/admin/service-balance` and the receipt.
- [ ] **Step 2: Run** both files. Expected: FAIL, module and route missing.
- [ ] **Step 3: Implement.** Cards on every width; the popup is `md_dialog`, focus on its first field or Batal, as `ServiceCorrection`. Times in the store's zone. The minute's tick only when `connected?/1`. The history's corrector depends on `transaction.source`.
- [ ] **Step 4: Run** both files and `service_history_live_test.exs`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(tangani-layanan-pusat): the operator's Transaksi page`.

### Task 4: Reconciliation with SBI, and the docs

**Files:** Modify `reconciliation.ex`, `central_desk.ex`, `deposit_live/reconcile.ex`, router, `CLAUDE.md`, `docs/IA.md`, `docs/SAAS-multi-pemilik.md`, `docs/DEPLOYMENT.md`. Create `reconcile_rows.ex`, `central_reconcile.ex`. Tests: extend `services_central_desk_test.exs`; create `test/zahlungs_web/live/platform_live/central_reconcile_test.exs`.

**Interfaces:**
- Produces `CentralDesk.reconcile(operator, date, today \\ LocalTime.today()) :: {:ok, %{rows, summary, date}} | {:error, :not_platform_admin | :no_account | :future_date | :credentials | :unsupported | :unavailable}` and `CentralDesk.recheck_row(operator, row) :: {:ok, row} | {:error, reason}`.
- Every row gains `our_cost` (`cost` for an own service, `provider_cost` for a central one); comparisons, `summarize/1` and the shared row read it. New kind `:own_account`, last before `:matched`, only in the central report.
- Produces `ReconcileRows.chips/1`, `row/1` (slot `actions`, attr `organization`), `visible/2`, `same_status?/2`, `cost_note/1`; `DepositLive.Reconcile` keeps the last two as delegates.
- Route `live "/services/reconcile", PlatformLive.CentralReconcile, :index`, above `/services/:id/edit`.

- [ ] **Step 1: Write the failing tests** (`StubClient.respond("history", …)`)
  - `"one day of every organization, each service in one kind"`: `follow`, `conflict`, `pending_there`, `ours_only`, `cost_diff`, `theirs_only`, `matched` over two organizations.
  - `"compares SBI's charge with the operator's cost, not harga usaha"`: `provider_cost` 10.150 against 10.150 → matched; against 10.200 → difference 50; none recorded → `cost_diff`, `our_cost` nil.
  - `"a ref of an organization's own account is named, and is not money without a transaction"`: `:own_account`, `ours` nil, `theirs_only_total` 0.
  - `"a page that fails: no report"`; `"no account"`; `"a future date"`; the last two without a request.
  - `"recheck_row settles through apply_result and never sends"`; the balance comes back on a failure.
  - Page: `"asks SBI only on Cocokkan"`; `"rows name their organization"`; `"a conflict's popup corrects and the row becomes Cocok"`; `"Lewat akun usaha has no button"`; superadmin only.
- [ ] **Step 2: Run** both files. Expected: FAIL.
- [ ] **Step 3: Implement** the context, then extract `ReconcileRows`, then the page. Cocokkan runs in `start_async/3` (many pages of history), the button disabled meanwhile, a second press ignored; a crash says "Riwayat SBI belum bisa diambil, coba lagi."
- [ ] **Step 4: Run** both files and every test file matching `grep -liE "reconcil|rekonsiliasi" -r test`. Expected: PASS, the existing ones unchanged.
- [ ] **Step 5: Docs:** `CLAUDE.md` (the "Central services sold by an organization" section, the new module, the pages), `IA.md` (two pages), `SAAS-multi-pemilik.md`, `DEPLOYMENT.md`: a real organization may be switched once SBI confirms reselling through one account. Remove what says to wait for 3b.
- [ ] **Step 6: Commit** `feat(tangani-layanan-pusat): reconcile central services with SBI`.

## Closing checks

- `mix format --check-formatted` and `mix credo`. Expected: clean.
- `mix compile --force --warnings-as-errors`. Expected: exit 0.
- Full suite in 4 parallel groups (central and wallet files in one), then the concurrency file alone. Expected: 0 failures.
- Browser, read only, if a superadmin is signed in: the two pages and Layanan pusat, desktop and mobile. No button that saves, no Cocokkan (it asks the real SBI).
