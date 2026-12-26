# Peringatan saldo SBI pusat Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The platform operator is warned on every platform page when their own balance at SBI runs low, is gone, or can't be checked.

**Architecture:** A small GenServer asks the provider for the balance every 10 minutes and stores the outcome on the one `central_service_accounts` row. `Zahlungs.CentralServices.ProviderBalance` holds the rule, the check, the limit and the broadcast. One `on_mount` hook plus the app layout show a bar on all platform pages; the Akun SBI page shows the details.

**Tech Stack:** Elixir, Phoenix LiveView, Ecto on MariaDB. No new dependency.

**Spec:** `docs/superpowers/specs/2026-12-24-peringatan-saldo-sbi-design.md`

## Global Constraints

- Limit: whole rupiah, 0 to 1.000.000.000, default 500000; 0 = only "Habis".
- Check every 10 minutes and once shortly after boot, only with an account **and** an active organization on central services.
- "Tidak bisa dicek" after failing for 1 hour or more; it goes before Habis and Menipis.
- It only warns: no sale is refused because of it.
- Reading, checking and the limit: superadmin only, by the role in the database (`{:error, :not_platform_admin}`).
- An organization never sees SBI's balance. Credentials never reach a log.
- Tests never call SBI (`Sbi.StubClient`); every test here is `async: false` and starts with `clear_central_services/0`.
- UI texts in Indonesian, MD3 components, LF line endings. Times as elsewhere in the app: `%H:%M` (the spec's sketch has a dot).
- Made-up data only. Commits: `type(peringatan-saldo-sbi): subject` + the Co-Authored-By line.

## Review Focus

1. The account is replaced while a check is under way → the old account's balance is not stored (Task 2).
2. The provider's code raises on an unexpected answer → counts as a failed check, not as silence (Task 2).
3. An organization is switched to or from central services while a platform page is open → the bar appears or goes without a reload (Tasks 2 and 4).
4. The last check was yesterday or earlier → the bar says the date, not only the time (Task 4).
5. A round fails for good (database gone) → the checker keeps its schedule (Task 2).

---

### Task 1: The stored balance, the limit and the rule

**Files:**
- Create: `priv/repo/migrations/20261224100000_add_provider_balance.exs`
- Create: `lib/zahlungs/low_balance_limit.ex`
- Create: `lib/zahlungs/central_services/provider_balance.ex`
- Modify: `lib/zahlungs/central_services/account.ex`, `lib/zahlungs/organizations/organization.ex`, `lib/zahlungs/service_wallets.ex`
- Test: `test/zahlungs/central_services/provider_balance_test.exs`

**Interfaces:**
- Produces:
  - `Account` fields `low_balance_limit` (default 500000), `balance`, `balance_checked_at`, `balance_failing_since` (naive UTC), `balance_error` (string).
  - `Zahlungs.LowBalanceLimit.changeset(struct, attrs) :: Ecto.Changeset.t()`: the rules now in `Organization.low_balance_limit_changeset/2`, moved as they are; `Organization.low_balance_limit_changeset/2` delegates to it.
  - `ProviderBalance.level(%Account{} | nil, selling? :: boolean, now :: NaiveDateTime.t()) :: :unreachable | :empty | :low | nil`
  - `ProviderBalance.status(operator) :: {:ok, nil | %{level, balance, checked_at, failing_since, error, limit}} | {:error, :not_platform_admin}` (nil without an account)
  - `ProviderBalance.set_limit(operator, amount) :: {:ok, account} | {:error, :not_platform_admin | :no_account | changeset}`
  - `ProviderBalance.subscribe/0`, `announce/0` → message `:provider_balance_changed` on topic `"central_services:balance"`
  - `ServiceWallets.spendable(operator) :: {:ok, Decimal.t()} | {:error, :not_platform_admin}`: sum of balances above 0 of active organizations on central services (0 when none).

- [ ] **Step 1: Write the failing tests**

```elixir
test "the rule, in its order" do
  now = ~N[2026-12-24 07:00:00]
  account = fn attrs -> struct(%Account{low_balance_limit: Decimal.new(500_000)}, attrs) end
  level = fn attrs -> ProviderBalance.level(account.(attrs), true, now) end
  d = &Decimal.new/1

  assert level.(%{}) == nil
  assert level.(%{balance: d.(500_000)}) == nil
  assert level.(%{balance: d.(499_999)}) == :low
  assert level.(%{balance: d.(0)}) == :empty
  assert level.(%{balance: d.(-1)}) == :empty
  assert level.(%{balance: d.(1), low_balance_limit: d.(0)}) == nil
  assert level.(%{balance: d.(900_000), balance_failing_since: ~N[2026-12-24 06:00:01]}) == nil
  assert level.(%{balance: d.(0), balance_failing_since: ~N[2026-12-24 06:00:00]}) == :unreachable
  assert ProviderBalance.level(account.(%{balance: d.(0)}), false, now) == nil
  assert ProviderBalance.level(nil, true, now) == nil
end
```

  Plus: `"the limit is whole rupiah from 0 to a billion"` (0, 750000 and 1000000000 stored; -1, 1000.5, 1000000001 and "" refused with the messages of `Organization`; no account → `:no_account`; a subscriber gets `:provider_balance_changed`); `"is the platform operator's only"` (`status`, `set_limit`, `ServiceWallets.spendable` for a cashier, an admin, and an admin struct with a faked role); `"the balances organizations can still spend"` (two active central organizations with 300000 and -5000, one own-source with 900000, one suspended central with 700000 → 300000).

- [ ] **Step 2: Run** `MIX_ENV=test mix test test/zahlungs/central_services/provider_balance_test.exs` — Expected: FAIL, `ProviderBalance` undefined.
- [ ] **Step 3: Migration** on `central_service_accounts`: `low_balance_limit` decimal(15,2) null false default 500000; `balance` decimal(15,2); `balance_checked_at`, `balance_failing_since` `:naive_datetime`; `balance_error` string 255. `change/0`, reversible.
- [ ] **Step 4: Implement** the interfaces above. `selling?` in `status/1` is `Repo.exists?` of an organization `status == "active" and service_source == "central"`.
- [ ] **Step 5: Run** the new file and `test/zahlungs/service_wallets_test.exs` — Expected: PASS.
- [ ] **Step 6: Commit** `feat(peringatan-saldo-sbi): keep the provider's balance, its limit and the rule`

### Task 2: Checking the balance

**Files:**
- Create: `lib/zahlungs/services/balance_checker.ex`
- Modify: `lib/zahlungs/central_services/provider_balance.ex`, `lib/zahlungs/central_services.ex`, `lib/zahlungs/application.ex`, `config/test.exs`
- Test: `test/zahlungs/central_services/provider_balance_test.exs`, `test/zahlungs/services/balance_checker_test.exs`

**Interfaces:**
- Consumes: Task 1; `CentralServices.connection/1`; `Deposits.ask_balance/2` (`{:ok, balance | nil}` or `{:error, message}`).
- Produces:
  - `ProviderBalance.check(operator) :: :ok | {:error, :not_platform_admin | :no_account}`: always asks; a failed check is stored, and is still `:ok`.
  - `ProviderBalance.check_in_background() :: :ok | :skipped`: same check, no acting user, skipped without an account or a selling organization.
  - `Zahlungs.Services.BalanceChecker` (GenServer, first round 20 s, then every 10 minutes), started unless `config :zahlungs, :provider_balance_checker` is false (test).

- [ ] **Step 1: Write the failing tests**, answers by `StubClient.expect("balance", ...)`:
  - `"a check stores the balance and its time"`: saldo 320000 → `status` has balance 320000, `checked_at` set, `error` nil; subscriber told.
  - `"a failure keeps the last balance and the time it began"`: success, then `{:error, :timeout}`; balance and `checked_at` kept, `error == "SBI tidak menjawab."`; set `balance_failing_since` back 2 hours by `update_all`, fail again → unchanged and `level == :unreachable`; then a success clears both.
  - `"credentials that can't be read are a failure"`: credentials "rusak" → `error == "Kredensial tidak bisa dibaca. Isi ulang kredensialnya."`, nothing sent.
  - `"code that raises is a failure"`: `StubClient.respond("balance", fn _ -> raise "4711" end)` → `error == "Jawaban penyedia tidak dikenal."`, and `capture_log` doesn't contain "4711".
  - `"the answer for a replaced account is dropped"`: `respond("balance", fn _ -> save_account(operator, other credentials); ok(saldo 1) end)` → balance nil, error nil.
  - `"saving the account forgets the balance, not the limit"`: limit 750000 and a balance stored; save → balance, checked_at, failing_since, error nil, limit 750000; subscriber told.
  - `"asks by itself only when somebody sells"`: no account → `:skipped`; account, no central organization → `:skipped`; only a suspended one → `:skipped`; an active one → `:ok`; `StubClient.requests()` has exactly one.
  - `"switching an organization tells the open pages"`: `set_source/3` to central, then to central again → one message.
  - `balance_checker_test`: `handle_info(:tick, nil)` stores the balance and returns `{:noreply, nil}`; with the table's row made unreadable by a stubbed raise it still returns `{:noreply, nil}` and schedules the next tick.
- [ ] **Step 2: Run** both files — Expected: FAIL, `check/1` undefined.
- [ ] **Step 3: Implement.** The outcome is written by `update_all` on `id == 1 and credentials == ^the ones asked with`, `balance_failing_since` as `COALESCE(balance_failing_since, now)`. `save_account/2` adds the four balance fields to its `:replace` list (not the limit) and announces; `set_source/3` announces beside `Services.announce_selling/1`. A raise is rescued around the provider call only and logged by its exception module's name. `BalanceChecker` mirrors `Services.StatusChecker`, scheduling the next tick after the rescue.
- [ ] **Step 4: Run** both files and `test/zahlungs/central_services_test.exs` — Expected: PASS.
- [ ] **Step 5: Commit** `feat(peringatan-saldo-sbi): check the provider's balance every ten minutes`

### Task 3: The Akun SBI page

**Files:**
- Modify: `lib/zahlungs_web/live/platform_live/central_account.ex`, `lib/zahlungs_web/components/wallet_level.ex`, `lib/zahlungs_web/live/service_wallet_live.ex`, `lib/zahlungs/central_services.ex` (remove `check/1`)
- Test: `test/zahlungs_web/live/platform_live/central_account_test.exs`, `test/zahlungs/central_services_test.exs` (its check test goes; Task 2 covers it)

**Interfaces:**
- Consumes: `ProviderBalance.status/1`, `check/1`, `set_limit/2`, `subscribe/0`; `ServiceWallets.spendable/1`.
- Produces: `WalletLevel.limit_text(limit)` and `WalletLevel.limit_dialog(assigns)` (attr `limiting`: `%{value, error}`), moved from `ServiceWalletLive` unchanged (ids `limit-dialog`, `limit-form`, `limit-amount`; events `open_limit`, `close_limit`, `save_limit`), used by both pages.

- [ ] **Step 1: Write the failing tests**
  - `"asks SBI only when told to"` rewritten: mount sends nothing and shows "Belum dicek."; `event("check")` with saldo 320000 shows "Rp 320.000", "Menipis" (with an active central organization) and "Dicek"; then a timeout shows "Pengecekan terakhir gagal: SBI tidak menjawab.", "Periksa kredensial dan alamat IP server di SBI." and still "Rp 320.000".
  - `"the limit is changed in a popup"`: "750.000" saved → "Ingatkan bila di bawah Rp 750.000"; "750.000,50" refused, popup open with the text kept.
  - `"compares with what organizations can spend"`: shows "Saldo usaha yang bisa terpakai" and the sum.
  - `"follows a check made elsewhere"`: connected mount, `info(socket, :provider_balance_changed)` after `ProviderBalance.check/1` shows the new balance and keeps typed form values.
  - without an account: no "Cek sekarang".
- [ ] **Step 2: Run** the file — Expected: FAIL on "Belum dicek.".
- [ ] **Step 3: Implement** the section of the spec's sketch, its button "Cek sekarang" (`phx-disable-with="Menghubungi SBI..."`), region `id="provider-balance"` with `role="status"`.
- [ ] **Step 4: Run** the file, `test/zahlungs/central_services_test.exs` and `test/zahlungs_web/live/service_wallet_live_test.exs` — Expected: PASS.
- [ ] **Step 5: Commit** `feat(peringatan-saldo-sbi): balance, limit and check on the Akun SBI page`

### Task 4: The bar on every platform page

**Files:**
- Create: `lib/zahlungs_web/components/provider_balance_bar.ex`
- Modify: `lib/zahlungs_web/router.ex` (platform `live_session`), `lib/zahlungs_web/components/layouts/app.html.heex`, `lib/zahlungs_web/components/md_components.ex` (icons `warning`, `error`), `CLAUDE.md`, `docs/DEPLOYMENT.md`
- Test: `test/zahlungs_web/components/provider_balance_bar_test.exs`

**Interfaces:**
- Consumes: `ProviderBalance.status/1`, `subscribe/0`.
- Produces: `ZahlungsWeb.ProviderBalanceBar.on_mount(:default, params, session, socket)`, listed after `:ensure_platform_admin`; assigns `:provider_warning` (the status when it has a level, else nil), subscribes when connected and attaches `changed/2` as a `:handle_info` hook. `changed(:provider_balance_changed, socket) :: {:halt, socket}` reloads it; any other message `{:cont, socket}`. For the view `PlatformLive.CentralAccount` it does nothing: that page handles the message itself. `bar(assigns)` (attrs `status`, `now` default the current UTC time).

- [ ] **Step 1: Write the failing tests**
  - `bar/1` rendered: low → "Saldo SBI menipis: Rp 320.000 · dicek 14:20"; empty → "Saldo SBI habis: Rp 0"; unreachable → "Saldo SBI tidak bisa dicek sejak 13:20 · terakhir Rp 320.000, dicek 13:10"; unreachable without a balance has no "terakhir"; checked the day before → contains "23 Dec 2026 14:20"; all link to `/platform/services/account` with "Lihat".
  - `get/2` as the operator with a low balance and an active central organization: the bar is on `/platform/organizations`, `/platform/monitoring` and `/platform/services`, not on `/platform/services/account`; not on an admin's `/home`; gone after the balance is enough.
  - `changed/2` on a hand-built socket: reloads and halts; another message continues.
- [ ] **Step 2: Run** the file — Expected: FAIL, module undefined.
- [ ] **Step 3: Implement**; the bar sits in `app.html.heex` above the white card, `role="status"`, `bg-warning-container` or `bg-error-container` (Habis), icon plus words, wrapping on a phone.
- [ ] **Step 4: Run** the file and `test/zahlungs_web/live/platform_live_test.exs` — Expected: PASS.
- [ ] **Step 5: Docs.** `CLAUDE.md`: the central services bullet (rule, module, checker, config key, bar; `check/1` gone). `docs/DEPLOYMENT.md`: line ~299 (no automatic warning) and the "Tes koneksi" of the central account now "Cek sekarang"; first real trial: confirm SBI accepts a balance question every 10 minutes.
- [ ] **Step 6: Commit** `feat(peringatan-saldo-sbi): warn the operator on every platform page`

## Closing checks

- [ ] `mix format --check-formatted`, `mix credo`, `MIX_ENV=test mix compile --warnings-as-errors` — Expected: clean.
- [ ] Rollback and migrate again on the **test** database — Expected: both succeed.
- [ ] Whole suite in its parallel groups, with the three new test files added to the not-async group — Expected: 0 failures.
- [ ] One fresh reviewer over the whole branch.
- [ ] Migration on the dev database, then look at the Akun SBI page and one platform page in the browser, read only: no "Cek sekarang", no organization switched.
