# Rekening tujuan Transfer Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Admins keep a list of bank accounts for Transfer; a transfer sale, repayment or service records which account received the money and shows it to the cashier, on receipts and per shift.

**Architecture:** New owned table `transfer_accounts` behind a new context `Zahlungs.TransferAccounts`. `Organizations.payment_methods/1` counts Transfer only with an active account, so every screen and server check follows. Each of `Sales.create_sale/3`, `Customers.receive_payment/3`, `Services.record/3` calls one helper inside its transaction that locks the chosen account and returns the two columns to copy.

**Tech Stack:** Phoenix 1.8 / LiveView 1.2, Ecto + MyXQL, MD3 components (`md_dialog`, `md_chip`, `md_copy_button`).

**Spec:** `docs/superpowers/specs/2026-12-15-rekening-transfer-design.md`

## Global Constraints

- Code, comments and commits in English; UI copy in Indonesian, exactly as given here.
- No new dependencies. LiveView tests use `ZahlungsWeb.LiveDriver`; ids from `JS.push` may arrive as integers or strings.
- Tests use made-up values only: `Bank Contoh`, `1234567890`, `Toko Contoh`, `Bank Lain`, `9876543210`. Never values from the dev database.
- `account_number`: stored digits only (spaces and `-` removed), 5-20 digits. `bank_name` 1-50 chars, `account_holder` 1-100, both trimmed. Unique per organization on (`bank_name`, `account_number`).
- `transfer_to` text is exactly `"#{bank_name} #{account_number} a.n. #{account_holder}"`.
- Error copy: `:transfer_account_required` → "Pilih rekening tujuan transfer."; `:transfer_account_off` → "Rekening tujuan ini tidak aktif. Pilih yang lain."
- Admin actions check the role in the database (`admin_in_db?` pattern from `Organizations`), else `{:error, :not_admin}`.
- Commit format `type(rekening-transfer): subject` + `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.

## Review Focus

1. Account deactivated while a cashier has it selected → refused with the `:transfer_account_off` copy, cart kept, choices reloaded (Task 4 test).
2. An account id of another organization in params → `:transfer_account_off`, never recorded (Task 2 test).
3. Account edited after a sale → the old sale's `transfer_to` unchanged (Task 2 test).
4. Non-transfer method sent with a `transfer_account_id` → stored nil (Task 2 test).
5. Number typed `"123-456 7890"` → stored `"1234567890"`; `"12ab34"` rejected (Task 1 test).

---

### Task 1: Accounts, their context, and "Transfer is on only with an account"

**Files:**
- Create: `priv/repo/migrations/20261215120000_create_transfer_accounts.exs`, `lib/zahlungs/transfer_accounts.ex`, `lib/zahlungs/transfer_accounts/account.ex`, `test/zahlungs/transfer_accounts_test.exs`
- Modify: `lib/zahlungs/organizations.ex` (`payment_methods/1`), `lib/zahlungs/sales/sale.ex`, `lib/zahlungs/customers/payment.ex`, `lib/zahlungs/services/transaction.ex` (fields only), `test/support/fixtures/stores_fixtures.ex`, `test/zahlungs/organizations_test.exs`

**Interfaces:**
- Produces:
  - `%Zahlungs.TransferAccounts.Account{id, organization_id, bank_name, account_number, account_holder, active}`
  - `TransferAccounts.list(opts \\ []) :: [Account.t()]` — current org (Repo guard), ordered by `bank_name, account_number`; `active_only: true` filters.
  - `TransferAccounts.create(user, attrs) :: {:ok, Account} | {:error, Changeset} | {:error, :not_admin}`
  - `TransferAccounts.update(user, account, attrs)` same returns; `TransferAccounts.set_active(user, account, boolean)` same returns.
  - `TransferAccounts.get!(id)`, `TransferAccounts.any_active?(organization_id) :: boolean`
  - `TransferAccounts.label(account) :: String.t()` (the `transfer_to` text).
  - Fields `transfer_account_id` + `transfer_to` on `Sale`, `Customers.Payment`, `Services.Transaction` (not cast from params).
  - Fixture `transfer_account_fixture(attrs \\ %{}) :: Account` in `StoresFixtures` (created through an admin of `default_org()`; defaults `Bank Contoh` / unique 10-digit number / `Toko Contoh`).

- [ ] **Step 1: Write the failing tests** in `test/zahlungs/transfer_accounts_test.exs`:
  - `"an admin adds an account; the number keeps digits only"`: create with `account_number: "123-456 7890"` → `account_number == "1234567890"`, `active == true`.
  - `"a number with letters or of the wrong length is refused"`: `"12ab34"`, `"1234"`, 21 digits → `{:error, %Ecto.Changeset{}}` with error on `:account_number`.
  - `"the same bank and number twice in one organization is refused"`; a second organization (`organization_fixture/1` + `in_org/2`) may use it.
  - `"a cashier can't add, change or deactivate"` → `{:error, :not_admin}` for all three.
  - `"label reads bank, number and holder"` → `"Bank Contoh 1234567890 a.n. Toko Contoh"`.
  - `"list hides another organization's accounts; active_only drops inactive"`.
  - In `organizations_test.exs`: `"transfer counts only with an active account"`: with all methods on and no account, `"transfer" not in payment_methods(org.id)`; after `transfer_account_fixture()` it is in; after `set_active(admin, acc, false)` it is out again.
- [ ] **Step 2: Run** `mix test test/zahlungs/transfer_accounts_test.exs test/zahlungs/organizations_test.exs` — Expected: FAIL (module `Zahlungs.TransferAccounts` undefined).
- [ ] **Step 3: Migration** — table `transfer_accounts` (`organization_id` FK `on_delete: :delete_all`, `bank_name` string 50, `account_number` string 20, `account_holder` string 100, `active` boolean not null default true, timestamps), unique index `[:organization_id, :bank_name, :account_number]`; add `transfer_account_id` (`references(:transfer_accounts, on_delete: :nilify_all)`, null) and `transfer_to` (string 200, null) to `sales`, `customer_payments`, `service_transactions`.
- [ ] **Step 4: Implement** schema (changeset trims, strips `~r/[\s-]/` from the number, validates `~r/^\d{5,20}$/`, `Organizations.put_organization/1`, `unique_constraint`), the context functions above, and in `Organizations.payment_methods/1` drop `"transfer"` unless `TransferAccounts.any_active?(organization_id)`. Update the `payment_methods/1` doc.
- [ ] **Step 5: Fix existing tests that pick Transfer.** Run `mix test`; every failure from Transfer now being off gets `transfer_account_fixture()` in its setup (and, after Task 2, a `transfer_account_id`). Expected afterwards: full suite green.
- [ ] **Step 6: Commit** `feat(rekening-transfer): transfer accounts, and Transfer only with one`.

### Task 2: The server records the account

**Files:**
- Modify: `lib/zahlungs/transfer_accounts.ex`, `lib/zahlungs/sales.ex`, `lib/zahlungs/customers.ex`, `lib/zahlungs/services.ex`
- Test: `test/zahlungs/sales_test.exs`, `test/zahlungs/customers_test.exs`, `test/zahlungs/services_test.exs`

**Interfaces:**
- Consumes: Task 1 schema and fields.
- Produces: `TransferAccounts.lock_for(method, account_id) :: {:ok, %{transfer_account_id: id | nil, transfer_to: String.t() | nil}} | {:error, :transfer_account_required | :transfer_account_off}` — for `method != "transfer"` returns `{:ok, %{transfer_account_id: nil, transfer_to: nil}}`; otherwise `SELECT ... FOR UPDATE` on an active account of the current org. Callers read the id from `payment[:transfer_account_id] || payment["transfer_account_id"]` (sales) or `attrs["transfer_account_id"]` (repayments, services); blank string = nil.

- [ ] **Step 1: Write the failing tests** (one block per context, same shape):
  - `"a transfer sale copies its account"` → `sale.transfer_account_id == acc.id`, `sale.transfer_to == "Bank Contoh 1234567890 a.n. Toko Contoh"`.
  - `"a transfer without an account is refused"` → `{:error, :transfer_account_required}`, no sale.
  - `"an inactive account, or another organization's, is refused"` → `{:error, :transfer_account_off}`.
  - `"a cash sale ignores an account sent along"` → both fields nil.
  - `"changing the account later leaves the sale as it was"` (sales only): `update(admin, acc, %{bank_name: "Bank Lain"})`, reload sale → `transfer_to` unchanged.
  - Same first three for `Customers.receive_payment/3` and `Services.record/3`.
- [ ] **Step 2: Run** `mix test test/zahlungs/sales_test.exs test/zahlungs/customers_test.exs test/zahlungs/services_test.exs` — Expected: the new tests FAIL.
- [ ] **Step 3: Implement** `lock_for/2`; call it inside each transaction after the shift is locked, put the returned map on the struct before insert, `Repo.rollback/1` its error. Add both errors to each function's doc.
- [ ] **Step 4: Run** the same command — Expected: PASS.
- [ ] **Step 5: Commit** `feat(rekening-transfer): a transfer records the account it went to`.

### Task 3: Accounts on the Metode pembayaran page

**Files:**
- Modify: `lib/zahlungs_web/live/payment_method_live.ex`
- Test: `test/zahlungs_web/live/payment_method_live_test.exs`

**Interfaces:**
- Consumes: Task 1 context.
- Produces: events `new_account`, `edit_account` (`%{"id" => id}`), `save_account` (`%{"account" => attrs}`), `toggle_account` (`%{"id" => id}`), `close_account`.

- [ ] **Step 1: Write the failing tests:**
  - `"lists the accounts under Transfer"`: page shows `Bank Contoh`, `1234567890`, `Toko Contoh`, and "Nonaktif" for an inactive one.
  - `"adds an account"`: `new_account` → `save_account` with valid attrs → flash "Rekening disimpan.", listed.
  - `"a bad number shows the field's error and keeps the dialog open"`.
  - `"edits and deactivates an account"` → flash "Rekening disimpan." / listed as "Nonaktif"; `toggle_account` again → active.
  - `"warns when Transfer is ticked without an active account"`: text "Transfer belum tampil di kasir: tambahkan rekening aktif."; gone once an active account exists.
- [ ] **Step 2: Run** `mix test test/zahlungs_web/live/payment_method_live_test.exs` — Expected: the new tests FAIL.
- [ ] **Step 3: Implement.** Below the methods form, a section "Rekening tujuan transfer": one row per account (bank, number, holder, "Nonaktif" badge when inactive, buttons "Ubah", "Nonaktifkan"/"Aktifkan"), button "Tambah rekening"; form in `md_dialog` with `md_text_field`s "Nama bank", "Nomor rekening", "Atas nama", buttons "Batal" / "Simpan". The ticked state for the warning comes from the organization's `accepts_transfer`, not from `payment_methods/1`. `:not_admin` → flash "Hanya admin yang bisa mengubah rekening.". Hint for transfer becomes "Dicatat saja; pelanggan mentransfer ke rekening di bawah".
- [ ] **Step 4: Run** — Expected: PASS.
- [ ] **Step 5: Commit** `feat(rekening-transfer): the admin keeps the transfer accounts`.

### Task 4: Cashier screen and the Piutang panel

**Files:**
- Modify: `lib/zahlungs_web/live/cashier_live.ex`
- Test: `test/zahlungs_web/live/cashier_live_test.exs`

**Interfaces:**
- Consumes: `TransferAccounts.list(active_only: true)`, Task 2 errors.
- Produces: assigns `transfer_accounts`, `transfer_account_id`; event `set_transfer_account` (`%{"id" => id}`); `confirm_checkout` sends `transfer_account_id`; `receive_payment` reads `params["transfer_account_id"]`.

- [ ] **Step 1: Write the failing tests:**
  - `"one account is picked by itself and shown in the popup"`: Transfer + `review_checkout` → popup html has `1234567890`, `Toko Contoh` and `data-copy="1234567890"`; confirmed sale has the account.
  - `"with two accounts the cashier must pick one"`: Transfer chosen, `can_checkout` false until `set_transfer_account`; chips show both banks.
  - `"an account turned off meanwhile: refused, the cart stays"`: deactivate after `review_checkout` → flash "Rekening tujuan ini tidak aktif. Pilih yang lain.", cart kept, `transfer_accounts` reloaded.
  - `"a repayment by transfer records its account"` in the Piutang panel.
- [ ] **Step 2: Run** `mix test test/zahlungs_web/live/cashier_live_test.exs` — Expected: the new tests FAIL.
- [ ] **Step 3: Implement.** Load accounts with `load_methods/1`; auto-select when exactly one; chips (`md_chip`) under the method choice when more than one and Transfer is chosen; `can_checkout` also needs an account when Transfer; popup block "Transfer ke" with bank, number (`text-title-lg`, `md_copy_button value={number}`), "a.n. holder". Errors `:transfer_account_off` / `:transfer_account_required` reload accounts and flash the Global Constraints copy. The Piutang panel: same chips (or the single account shown) when its method is transfer, field `transfer_account_id`.
- [ ] **Step 4: Run** — Expected: PASS.
- [ ] **Step 5: Commit** `feat(rekening-transfer): the cashier shows and records the account`.

### Task 5: Layanan screen

**Files:**
- Modify: `lib/zahlungs_web/live/service_live/index.ex`
- Test: `test/zahlungs_web/live/service_live_test.exs`

**Interfaces:**
- Consumes: as Task 4; the form's `"transfer_account_id"` goes to `Services.record/3`.

- [ ] **Step 1: Write the failing tests:** `"a service paid by transfer shows and records the account"` (review popup has `1234567890`; recorded transaction has `transfer_to`), `"with two accounts one must be picked"`, `"an account turned off meanwhile is refused and the form stays"`.
- [ ] **Step 2: Run** `mix test test/zahlungs_web/live/service_live_test.exs` — Expected: FAIL.
- [ ] **Step 3: Implement** as in Task 4, in the Layanan form and its review popup.
- [ ] **Step 4: Run** — Expected: PASS.
- [ ] **Step 5: Commit** `feat(rekening-transfer): services paid by transfer name the account`.

### Task 6: Receipts, sale detail, per account on the shift, docs

**Files:**
- Modify: `lib/zahlungs_web/controllers/receipt_html/show.html.heex`, `lib/zahlungs_web/controllers/service_receipt_html/*.heex`, `lib/zahlungs_web/controllers/customer_payment_receipt_html/show.html.heex`, `lib/zahlungs_web/components/core_components.ex` (`sale_receipt`), `lib/zahlungs/shifts.ex`, `lib/zahlungs_web/live/shift_live/index.ex`, `CLAUDE.md`, `docs/IA.md`
- Test: the three receipt controller tests, `test/zahlungs_web/live/sales_live_test.exs`, `test/zahlungs/shifts_test.exs`, `test/zahlungs_web/live/shift_live_test.exs`

**Interfaces:**
- Produces: `Shifts.transfer_totals(shift) :: [{transfer_to :: String.t(), Decimal.t()}]` ordered by `transfer_to` — completed sales' `total`, `success` services' `price`, repayments not cancelled; only rows with `transfer_to`.

- [ ] **Step 1: Write the failing tests:**
  - Each receipt for a transfer: `~r/<span>Ke<\/span><span>Bank Contoh 1234567890 a.n. Toko Contoh<\/span>/`; a cash receipt has no "Ke" row.
  - `sales_live_test`: sale detail shows `Ke` + the `transfer_to`.
  - `shifts_test`: `"transfer_totals adds sales, services and repayments per account"` — two accounts, expected `[{"Bank Contoh ...", Decimal}, {"Bank Lain ...", Decimal}]`; a returned sale and a failed service don't count.
  - `shift_live_test`: shift page shows "Transfer per rekening" with both rows; absent when there is none.
- [ ] **Step 2: Run** those files — Expected: FAIL.
- [ ] **Step 3: Implement** the "Ke" rows (`:if={@x.transfer_to}`), `transfer_totals/1` (three grouped queries merged in Elixir), the shift section. Add a `transfer_accounts` line to CLAUDE.md's tables list and a short bullet under `organizations.ex`'s payment methods; IA: the page now holds the accounts.
- [ ] **Step 4: Run** the files, then `mix test`, `mix credo`, `mix format --check-formatted` — Expected: all green.
- [ ] **Step 5: Commit** `feat(rekening-transfer): receipts and the shift name the account`.
