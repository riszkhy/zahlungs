# Menjual lewat layanan pusat (tahap 3a) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An organization switched to central services sells the operator's products through the operator's SBI account, each service cutting its prepaid balance exactly once and giving it back exactly once when it fails.

**Architecture:** The existing `Services` flow gains a source, `"own"` or `"central"`, decided when a service is recorded and kept on its row. A central product is sold through a link row in `service_products` that holds only the organization's margin; everything else is read from `central_service_products`. One function in `ServiceWallets` makes the balance follow a service's status, inside the transaction that changes it.

**Tech Stack:** Elixir, Phoenix 1.8, LiveView 1.2, MariaDB (myxql). No new dependencies.

**Spec:** `docs/superpowers/specs/2026-12-23-jual-layanan-pusat-design.md`

## Global Constraints

- An organization on `"own"` behaves as today: every existing service test passes unedited.
- SBI's cost, the operator's margin and SBI's own words never reach an organization's page, receipt, export or socket assigns.
- The balance changes only inside the database transaction that records the service or changes its status, and only on the locked row.
- Lock order: shift, organization, then transfer account and inquiry, then service row, then wallet, always last.
- A timeout or network error is pending, never failed.
- Role, organization and source are read from the database, never from params.
- Money is typed through `AmountInput.strict/1` and `MoneyInput` with `data-strict`; a margin is cleared when its kind changes.
- Tests never call SBI. Made-up data only. UI in Indonesian, MD3.
- Tests run on the separate test database (`config/local.secret.exs`); one suite at a time.

## Review Focus

- The switch flips while a cashier has a bill checked, or the payment popup open: nothing is sold from the wrong source (Task 4).
- A result arrives after the organization switched back: settled through the central account, balance returned (Task 4).
- The operator turns off, or re-prices, a product between the tile and the confirmation (Task 4).
- A percent margin of a central product whose harga usaha has cents: price shown equals price recorded (Task 2).
- SBI's failure text naming the account's balance doesn't reach the cashier, the history or a review line (Task 5).

---

### Task 1: The switch

**Files:**
- Create: `priv/repo/migrations/20261223130000_add_central_selling.exs`
- Modify: `lib/zahlungs/organizations/organization.ex`, `lib/zahlungs/central_services.ex`, `lib/zahlungs_web/live/platform_live/balances.ex`
- Test: `test/zahlungs/central_selling_test.exs`, `test/zahlungs_web/live/platform_live/balances_test.exs`

**Migration (all of 3a, reversible):** `organizations`: `service_source` (string 10, not null, default `"own"`), `service_source_at`, `service_source_by_id`. `service_products.central_product_id` (reference, `on_delete: :restrict`, unique with `organization_id`). `service_transactions`: `source` (default `"own"`), `provider_cost` decimal, `provider_note` string 255, `wallet_charged` boolean default false; `deposit_account_id` nullable. `service_inquiries`: `source` default `"own"`; `deposit_account_id` nullable. `service_wallet_entries.service_transaction_id` (reference, indexed).

**Interfaces:**
- Produces: `CentralServices.set_source(operator, organization_id, "own" | "central") :: {:ok, organization} | {:error, :not_platform_admin | :not_found | :no_account | :invalid}`; `CentralServices.source(organization_id) :: "own" | "central"` (from the database).

- [ ] **Step 1: Failing tests:** every organization starts `"own"`; switching to central without an SBI account → `:no_account`; switching records who and when, and back; same source again changes nothing; cashier, admin and a forged superadmin are refused. Page: the state is shown, the button opens a popup naming the organization, only its confirmation switches, a second confirm does nothing.
- [ ] **Step 2: Run them.** `mix test test/zahlungs/central_selling_test.exs test/zahlungs_web/live/platform_live/balances_test.exs`. Expected: FAIL, `set_source/3` undefined.
- [ ] **Step 3: Implement.** The popup warns: "Koreksi dan tinjauan layanan pusat belum tersedia di halaman pengelola. Jangan dipakai untuk usaha sungguhan dulu." (3b removes it).
- [ ] **Step 4: Run them.** Expected: PASS. Then migrate down and up once on the test database: no error.
- [ ] **Step 5: Commit** (with the spec and this plan) `feat(jual-layanan-pusat): the operator switches an organization to central services`.

### Task 2: The organization's selling prices

**Files:**
- Create: `lib/zahlungs/services/central_catalog.ex`, `lib/zahlungs_web/live/service_product_live/central.ex`
- Modify: `lib/zahlungs/services/product.ex`, `lib/zahlungs/services.ex`, `lib/zahlungs/central_services.ex` (delete refused when linked), `lib/zahlungs_web/live/service_product_live/index.ex`, `lib/zahlungs_web/controllers/service_product_export_controller.ex`
- Test: `test/zahlungs/services/central_catalog_test.exs`, `test/zahlungs_web/live/service_product_live/central_test.exs`

**Interfaces:**
- Consumes: `CentralServices.source/1`, `business_price/1`, `business_bill_price/3`.
- Produces, in `Services.CentralCatalog`:
  - `offers(scope, opts) :: [%{central_id, name, category, operator, provider_code, business_price, product}]` for an admin: every active central product, `product` the link or nil. No SBI cost in the map.
  - `set_margins(admin, central_ids, attrs) :: {:ok, count} | {:error, :not_admin | :not_central | :none_chosen | :unavailable | changeset}`; `attrs`: `"margin_type"`, `"margin_value"`, `"price_rounding"`, `"bill_fee"`; all or nothing. `set_selling(admin, central_id, boolean)`.
  - `fill(product) :: product | nil`: a link row with name, category, operator, codes, `owner_check`, `ask_months`, `provider_status` from the central product and `cost` = harga usaha; nil when that one is inactive.
  - `bill_price(product, provider_total, months) :: %{price, cost}`, `cost` = harga usaha.
- `Services.list_products/1`, `count_products/1`, `get_product!/1` and `sellable_product/1` return the rows of the organization's current source, links already filled. `price_for/3` needs no change.

- [ ] **Step 1: Failing tests**
  - Harga usaha 10400 + 1600 → 12000; percent and rounding; raising the central margin by 100 raises the selling price by 100; harga usaha 10400.50 + 2.5%: `price_for/3` equals the listed price.
  - Bill: total 102500, operator fee 500, organization fee 1500, 2 months → cost 103500, price 106500.
  - Own products are hidden while on central and back unchanged afterwards; links never show on own.
  - A product without a margin, switched off by either side, or not `normal` at SBI isn't sold; margins survive being switched off.
  - Two organizations have their own margins for one central product; a cashier is refused; a central id that is inactive → `:unavailable`, nothing saved.
  - Deleting a linked central product → `{:error, :in_use}`, page: "Produk ini sudah dipakai usaha. Nonaktifkan saja."
  - Page: columns as in the spec, "Belum diatur", setting one and several, blank margin refused, typed text kept; the page and the export contain neither the SBI cost nor the operator's margin.
- [ ] **Step 2: Run them.** Expected: FAIL.
- [ ] **Step 3: Implement.** `/admin/services` renders the central view when the source is central; Produk baru, Perbarui dari SBI and the catalog search aren't there.
- [ ] **Step 4: Run them with** every `test/zahlungs/services*` file. Expected: PASS.
- [ ] **Step 5: Commit** `feat(jual-layanan-pusat): an organization's own margins on central products`.

### Task 3: The balance follows a service

**Files:**
- Modify: `lib/zahlungs/service_wallets.ex`, `lib/zahlungs/service_wallets/entry.ex`, `lib/zahlungs/services/transaction.ex`, `lib/zahlungs_web/live/service_wallet_live.ex`, `lib/zahlungs_web/live/platform_live/balances.ex`
- Test: `test/zahlungs/service_wallets_test.exs`

**Interfaces:**
- Produces: `ServiceWallets.follow(transaction, organization_id) :: {:ok, transaction} | {:error, :insufficient_balance}`, called inside a transaction with the row locked. Charged is due for a central service that is `processing` or `success`. Due and not charged: entry `service`, `-cost`; refused below zero **only** for a new `processing` service, since a status turned back to success may leave a negative balance. Charged and not due: entry `service_return`, `+cost`. Otherwise nothing. Entry note: code and product name.

- [ ] **Step 1: Failing tests:** cut, exactly enough, one rupiah short (no entry, no wallet change); returned on failure; called twice changes once; failed → success → failed gives four entries that sum to zero; an own service never writes; `balance_after` chain and wallet equal the sum of entries; both balance pages show "Layanan" and "Layanan gagal" with the code.
- [ ] **Step 2: Run them.** Expected: FAIL.
- [ ] **Step 3: Implement** through the existing private `record/2`.
- [ ] **Step 4: Run them.** Expected: PASS.
- [ ] **Step 5: Commit** `feat(jual-layanan-pusat): the balance follows a service's status, once`.

### Task 4: Recording, sending and settling

**Files:**
- Modify: `lib/zahlungs/services.ex`, `lib/zahlungs/services/inquiry.ex`, `lib/zahlungs/services/transaction.ex`, `lib/zahlungs/services/reconciliation.ex`
- Test: `test/zahlungs/services_central_test.exs`, `test/zahlungs/services_central_concurrency_test.exs`

**Interfaces:**
- Consumes: `CentralCatalog.fill/1`, `bill_price/3`, `ServiceWallets.follow/2`, `CentralServices.source/1`.
- Produces: `CentralServices.provider_connection() :: {:ok, adapter, credentials} | {:error, :credentials}` for background work, without a user; `Services.sellable?(store) :: boolean`, `Services.api?(store) :: boolean`; `record/3` also returns `{:error, :insufficient_balance}`; a private `connection_for(transaction)` used by sending, status checks and callbacks.

- [ ] **Step 1: Failing tests**
  - Recorded: `source`, `cost` and `quoted_cost` = harga usaha, `provider_cost` = SBI's cost (a bill: its total), no deposit account, balance cut; the store needs no deposit account.
  - Not enough: `:insufficient_balance`, no service, no entry, the inquiry still usable, SBI not asked.
  - Success with another actual cost: `provider_cost` changes; `cost` and balance don't.
  - Failure, refund and a repeated failure: returned once; the customer's money waits under "Perlu dikembalikan". Timeout: still cut.
  - A contradicting answer goes to review and leaves the balance.
  - Switched while processing, both directions: settled through the account that sent it. An inquiry from the other source → `:inquiry_expired`. A product of the other source → `:product_unavailable`. A product turned off → `:product_unavailable`; harga usaha changed after the quote → `:price_changed`.
  - Callback by ref with the central password settles; with another organization's account password → `:invalid_signature`.
  - `mark_success/3`, `mark_failed/3`, `correct_status/5`, `resolve_review/3` and `recheck_row/2` on a central service by an admin → `{:error, :central}`, balance untouched; `correctable?/1` is false.
  - SBI's message goes to `provider_note`; `provider_message` and `review_reason` are the general texts.
  - Concurrency, on real connections with their own organization, deleted again in `on_exit`: two cashiers and balance for one → one service, one refusal, balance 0; two failures at once → one return; a top-up beside a sale → both entries, right sum; no deadlock.
- [ ] **Step 2: Run them.** Expected: FAIL.
- [ ] **Step 3: Implement.** The source is read in `record/3`'s transaction with the organization's row locked `LOCK IN SHARE MODE` (MariaDB has no `FOR SHARE`), so a switch waits for it. `follow/2` runs last in `insert_transaction`, and after the update in `settle_result`. The wallet's change is announced after the commit.
- [ ] **Step 4: Run them with** every `test/zahlungs/services*` and `test/zahlungs/shifts*` file. Expected: PASS; the concurrency file 5 times in a row.
- [ ] **Step 5: Commit** `feat(jual-layanan-pusat): sell through the operator's account and the prepaid balance`.

### Task 5: Screens and docs

**Files:**
- Modify: `lib/zahlungs_web/live/service_live/index.ex`, `lib/zahlungs_web/live/service_live/history.ex`, `lib/zahlungs_web/components/service_correction.ex`, `lib/zahlungs_web/live/home_live.ex`, `lib/zahlungs/home.ex`, `CLAUDE.md`, `docs/IA.md`, `docs/SAAS-multi-pemilik.md`, `docs/DEPLOYMENT.md`
- Test: `test/zahlungs_web/live/service_live_central_test.exs`, `test/zahlungs/home_test.exs`

- [ ] **Step 1: Failing tests**
  - The cashier screen on central: only products with a margin, the api flow (Cek tagihan, Cek pelanggan), "Saldo tidak cukup, hubungi admin." with no amount on the page, and the popup closed.
  - Home shows Layanan for a store on central without a deposit account; "Perlu tindakan" doesn't count central reviews, which an admin can't decide.
  - No Koreksi status button and no manual marking on a central service; after 10 minutes the text is "Hubungi pengelola Zahlungs."
  - Confidentiality, with SBI's cost 10.150 and a failure text "Saldo Rp 7.654.321 tidak cukup": neither is on the cashier screen, history, receipt, service report, commission report or export.
- [ ] **Step 2: Run them.** Expected: FAIL.
- [ ] **Step 3: Implement,** and update the docs: invariants for the balance, the source, and what an organization may not see.
- [ ] **Step 4: Run them.** Expected: PASS.
- [ ] **Step 5: Commit** `feat(jual-layanan-pusat): the cashier, home and history on central services`.

## Closing checks

- `mix format --check-formatted` and `mix credo`: clean. `mix test`: 0 failures.
- The migration on the dev database only adds columns and allows `deposit_account_id` to be empty; ask the user first.
- In the browser, read only: `/platform/balances/:id`, `/admin/services`, `/services`. No switch turned on for a real organization.
