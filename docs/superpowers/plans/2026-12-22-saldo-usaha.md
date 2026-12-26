# Saldo Usaha (tahap 1) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The platform operator keeps a prepaid balance per organization; its admin reads it.

**Architecture:** An append-only ledger plus a stored balance, changed together under a row lock by one private function in `Zahlungs.ServiceWallets`. Two platform LiveViews' worth of screens in one module (`PlatformLive.Balances`, `:index` / `:show`) and a read-only admin LiveView (`ServiceWalletLive`). Service sales are untouched.

**Tech Stack:** Phoenix LiveView, Ecto/MyXQL. No new dependencies.

**Spec:** `docs/superpowers/specs/2026-12-22-saldo-usaha-design.md`

## Global Constraints

- UI text Indonesian; code, comments and commits English; LF line endings.
- Amounts: whole rupiah, 1 to 1,000,000,000 per entry. Note ≤ 255, trimmed; required for a correction.
- Top-up: active organizations only. Correction: any status, may go negative.
- Entries are never updated or deleted.
- Writers: role `superadmin` read from the database, never the struct.
- Cross-organization reads pass `skip_org_id: true` and an explicit organization id.
- Test data is made up (Toko Contoh, Kedai Contoh, Bank Contoh). Don't assert that tables are empty.
- No dev server while the full suite runs. Commit prefix `feat(saldo-usaha)`.

## Review Focus

- Confirm pressed twice, or sent with no popup open → nothing recorded (Task 2).
- The balance changes in another tab while the popup is open → the popup shows the new before/after (Task 2).
- "1.500,50" or "-5.000" typed as an amount → refused, not read as another number (Task 2).
- The organization is suspended between opening the popup and confirming → top-up refused with a message (Task 2).
- `/platform/balances/999999999` or `/abc` → back to the list with "Usaha tidak ditemukan.", no crash (Task 2).

---

### Task 1: The ledger

**Files:**
- Create: `priv/repo/migrations/20261222100000_create_service_wallets.exs`
- Create: `lib/zahlungs/service_wallets.ex`, `lib/zahlungs/service_wallets/wallet.ex`, `lib/zahlungs/service_wallets/entry.ex`
- Test: `test/zahlungs/service_wallets_test.exs`

**Interfaces (produces):**
- `ServiceWallets.balance(organization_id) :: Decimal` (0 without a row)
- `list_entries(organization_id, limit: 25, offset: 0) :: [%Entry{recorded_by: %User{}}]`, newest first by id; `count_entries(organization_id) :: integer`
- `list_wallets(superadmin, search: "") :: {:ok, [%{organization: %Organization{}, balance: Decimal}]} | {:error, :not_platform_admin}`
- `get_organization(superadmin, id) :: {:ok, %Organization{}} | {:error, :not_platform_admin | :not_found}`; `id` an integer or a string of digits
- `top_up(superadmin, organization_id, attrs)` / `correct(superadmin, organization_id, attrs) :: {:ok, %Entry{}} | {:error, :not_platform_admin | :not_found | :not_active | %Ecto.Changeset{}}`; attrs `"amount"`, `"note"`; a correction's amount is signed
- `change_entry(kind, attrs) :: %Ecto.Changeset{}` for the popup's first step
- `subscribe(organization_id)` → `{:service_wallet_changed, organization_id}`

- [ ] **Step 1: Migration.** `service_wallets`: `organization_id` (references, `on_delete: :delete_all`, not null, unique index), `balance` decimal(15,2) not null default 0. `service_wallet_entries`: `organization_id` (same), `kind` string(20) not null, `amount` and `balance_after` decimal(15,2) not null, `note` string(255), `recorded_by_id` references users `on_delete: :nilify_all`, timestamps; index `[:organization_id, :id]`.

- [ ] **Step 2: Failing tests**, one per line:
  - `balance/1` is 0 for an organization without a wallet
  - top-up 1_000_000 then correction -50_000: balance 950_000; `balance_after` 1_000_000 then 950_000; the sum of the entries' amounts equals the balance; `recorded_by_id` is the operator
  - amounts `"0"`, `"-1"`, `"1500.50"`, `"1000000001"`, `""`, `"abc"` are refused for a top-up and record nothing
  - a correction refuses `"0"`, `"1500.50"`, `"-1000000001"` and a blank note (`"   "`) with "isi alasan koreksi"
  - a correction below zero is accepted: balance -50_000
  - a top-up is `:not_active` for pending, suspended and rejected organizations; a correction works for a suspended one
  - an admin and a cashier get `:not_platform_admin`, also as `%{admin | role: "superadmin"}`
  - an unknown id, `"abc"` and nil are `:not_found`
  - organization A's `list_entries` and `balance` never show B's
  - `list_entries` is newest first and pages with `limit`/`offset`; `count_entries` counts all
  - `list_wallets`: an active organization without entries (0) is listed, a suspended one only once it has entries; search finds part of the name, and `%` is text
  - a subscriber gets the message after a success and none after a refusal

- [ ] **Step 3:** Run `mix test test/zahlungs/service_wallets_test.exs`. Expected: FAIL, `ServiceWallets` undefined.

- [ ] **Step 4: Implement.** The one writer, `record(organization_id, changeset)`, inside `Repo.transaction`: insert the wallet with `on_conflict: :nothing`, read it with `lock: "FOR UPDATE"`, new balance = balance + amount, insert the entry with `balance_after`, update the wallet. The organization's status is read inside that transaction for a top-up. Broadcast after the commit.

- [ ] **Step 5:** Same command. Expected: PASS.

- [ ] **Step 6:** Commit `feat(saldo-usaha): a prepaid balance per organization, with its ledger`, with the spec and this plan.

### Task 2: The operator's pages

**Files:**
- Create: `lib/zahlungs_web/live/platform_live/balances.ex`
- Modify: `lib/zahlungs_web/router.ex` (platform `live_session`: `/balances` `:index`, `/balances/:id` `:show`), `lib/zahlungs_web/components/layouts.ex` (`{"Saldo usaha", ~p"/platform/balances"}` after Organisasi)
- Test: `test/zahlungs_web/live/platform_live/balances_test.exs`

**Interfaces:**
- Consumes: Task 1, `ZahlungsWeb.AmountInput.typed/1`, `md_dialog`, `md_text_field`, `md_segmented`, `<.pagination>`.
- Events: `search` `%{"q"}`; `open` `%{"kind" => "topup" | "correction"}`; `review` `%{"entry" => %{"direction" => "add" | "subtract", "amount", "note"}}`; `back`; `cancel`; `confirm`; `page` `%{"to"}`.

- [ ] **Step 1: Failing tests:**
  - access by `get/2`: operator 200; admin and cashier redirected as on `/platform/organizations`; guest to log in
  - the list shows name, status and balance; search narrows it
  - top-up: `open` → `review` "1.000.000" → the popup names the organization, the amount, and the balance before and after → `confirm` → balance and entry shown, flash "Saldo Toko Contoh ditambah Rp 1.000.000."
  - correction with "subtract" 50.000 records -50_000; one that ends below zero shows "Saldo menjadi minus" before confirming
  - `confirm` a second time, and without a popup, records nothing
  - "1.500,50" and "-5.000" stay on the first step with an error, and what was typed is kept
  - an `info` of `{:service_wallet_changed, id}` with the popup open updates the before and after
  - suspended after `review`: `confirm` records nothing, flash "Usaha ini tidak aktif, saldonya tidak bisa ditambah."; the Tambah saldo button is absent for a suspended organization
  - unknown and non-numeric ids redirect to the list with "Usaha tidak ditemukan."
  - page 2 shows the 26th entry; `to` as integer, string and out of range all work

- [ ] **Step 2:** Run the file. Expected: FAIL, no such module/route.

- [ ] **Step 3: Implement** in MD3. The popup's state is one assign: `nil | %{step: :form | :review, kind, params, errors, amount, note}`. `confirm` runs only on `step: :review`, and clears the popup whatever the answer. The review step focuses Batal first. Times use `LocalTime` without a store.

- [ ] **Step 4:** Run the file plus `test/zahlungs_web/live/platform_live_test.exs`. Expected: PASS.

- [ ] **Step 5:** Commit `feat(saldo-usaha): the operator tops up and corrects a balance`.

### Task 3: The admin's page, and the docs

**Files:**
- Create: `lib/zahlungs_web/live/service_wallet_live.ex`
- Modify: `lib/zahlungs_web/router.ex` (admin `live_session`: `/admin/service-balance`), `lib/zahlungs_web/live/deposit_live/index.ex` (header link "Saldo layanan")
- Modify: `CLAUDE.md`, `docs/IA.md`, `docs/SAAS-multi-pemilik.md`
- Test: `test/zahlungs_web/live/service_wallet_live_test.exs`

**Interfaces:** Consumes Task 1's `balance/1`, `list_entries/2`, `count_entries/1`, `subscribe/1` with `current_scope.user.organization_id`.

- [ ] **Step 1: Failing tests:**
  - access: admin 200; cashier redirected as on `/admin/deposits`; guest to log in
  - shows the balance, the entries and "Pengelola Zahlungs", never the operator's email
  - "Belum ada saldo." without entries
  - the note "Saldo ini belum dipakai untuk layanan. Layanan masih memotong akun deposit Anda sendiri."
  - another organization's entries are absent, also with an `organization_id` in the params
  - `{:service_wallet_changed, id}` refreshes the page
  - `/admin/deposits` links to `/admin/service-balance`

- [ ] **Step 2:** Run the file. Expected: FAIL.
- [ ] **Step 3: Implement.** Paged by 25; times in the scope's store zone.
- [ ] **Step 4:** Run the file plus `deposit_live_test.exs`. Expected: PASS.
- [ ] **Step 5: Docs:** the module, both tables, the pages, and that no sale uses the balance yet.
- [ ] **Step 6:** Commit `feat(saldo-usaha): an admin reads the organization's service balance`.

## Closing checks

- `mix format --check-formatted` and `mix credo`: clean.
- `mix test` with no dev server running: 0 failures.
- `mix ecto.rollback` is **not** run: the database may hold real data.
