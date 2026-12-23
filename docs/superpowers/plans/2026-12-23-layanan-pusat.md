# Layanan pusat (tahap 2) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** The platform operator keeps one SBI account and one list of service products, with the price each organization will pay.

**Architecture:** A context `Zahlungs.CentralServices` over two new tables without `organization_id`; every function takes the acting superadmin, whose role is read from the database. It reuses the provider adapters, credential encryption, catalog cache and price arithmetic of the organizations' own services, which keep behaving as they do. MD3 LiveViews under `/platform/services`.

**Tech Stack:** Elixir, Phoenix 1.8, LiveView 1.2, MySQL (myxql). No new dependencies.

**Spec:** `docs/superpowers/specs/2026-12-23-layanan-pusat-design.md`

## Global Constraints

- Selling, `service_products` and `deposit_accounts` don't change; organizations see nothing of this.
- Superadmin only, by the role in the database (`Accounts.platform_admin?/1`), else `{:error, :not_platform_admin}`.
- Credentials are encrypted, redacted on the schema, and never shown, flashed or logged; a blank field keeps what is stored.
- Money is read with `AmountInput.strict/1` and typed into `MoneyInput` fields with `data-strict`; a percent with `AmountInput.typed/2`.
- SBI is asked only when a button is pressed or the catalog is searched. Tests never call SBI (`Sbi.StubClient`).
- Only made-up data in code, tests and docs. UI text in Indonesian.
- Tests that write the central tables are `async: false` and clear them first inside the sandbox (the database is shared with dev).
- One full suite at a time, with the dev server stopped.

## Review Focus

- Blank PIN or password while changing the member ID keeps the stored ones; choosing another provider doesn't reuse them (Task 1).
- Unreadable credentials (`secret_key_base` changed) give a message, not a crash (Task 1).
- A margin edited in another tab while the price update is on screen survives "Simpan perubahan"; a product deleted meanwhile is skipped (Task 3).
- SBI answers for some codes only: the others keep their cost and status (Task 3).
- Copy while another tab added one of the codes: all or nothing, with a message (Task 4).

---

### Task 1: The central account

**Files:**
- Create: `priv/repo/migrations/20261223120000_create_central_services.exs` (both tables, as in the spec; `provider_code` size 60, unique; money `decimal(15,2)`), `lib/zahlungs/central_services.ex`, `lib/zahlungs/central_services/account.ex`, `lib/zahlungs_web/live/platform_live/central_account.ex`
- Modify: `lib/zahlungs/deposits.ex`, `lib/zahlungs_web/router.ex`
- Test: `test/zahlungs/central_services_test.exs`, `test/zahlungs_web/live/platform_live/central_account_test.exs`, `test/support/fixtures/central_services_fixtures.ex`

**Interfaces:**
- Consumes: `Deposits.credential_fields/1`, `Deposits.Credentials`, `Services.Provider.adapter/1`.
- Produces: `CentralServices.get_account(operator) :: {:ok, %Account{} | nil} | {:error, :not_platform_admin}`; `save_account(operator, attrs) :: {:ok, account} | {:error, changeset | :not_platform_admin}` with `attrs` `%{"provider" => key, "credentials" => map}`; `connection(account) :: {:ok, adapter, credentials} | {:error, :credentials}`; `check(operator) :: {:ok, balance | nil} | {:error, message | :no_account | :not_platform_admin}`; `public_values(account) :: map`. Fixture `central_account_fixture(operator)`, `clear_central_services()`.

- [ ] **Step 1: Write the failing tests**
  - "is one account, saved again in place": two `save_account/2` leave one row, id 1; the raw `credentials` column contains neither the PIN nor the password; `inspect(account)` doesn't either.
  - "a blank field keeps what is stored": save `member "M1", pin "1111", password "rahasia"`, then `member "M2"` with blank others → `connection/1` gives `M2`, `1111`, `rahasia`.
  - "another provider starts empty": from `"sbi"` to `"fake"`, or back, never carries values over; missing ones give an error on `credentials` "lengkapi kredensial penyedia".
  - "is for the platform operator only": a cashier, an admin, and an admin struct with `role: "superadmin"` get `{:error, :not_platform_admin}` from all three functions.
  - "checking asks the provider": stub balance → `{:ok, Decimal}`; provider error → `{:error, message}`; no account → `:no_account`; credentials overwritten with junk bytes → `{:error, "Kredensial tidak bisa dibaca. Isi ulang kredensialnya."}`.
  - Page: guest, cashier and admin are redirected from `/platform/services/account`; saving shows "Akun SBI disimpan." and the page contains the member ID but no PIN or password; "Tes koneksi" shows "Terhubung. Saldo SBI Rp 2.450.000."
- [ ] **Step 2: Run them.** `mix test test/zahlungs/central_services_test.exs test/zahlungs_web/live/platform_live/central_account_test.exs`. Expected: FAIL, `CentralServices` undefined.
- [ ] **Step 3: Implement.** `Account` has `@primary_key {:id, :id, autogenerate: false}`, `field :credentials, :binary, redact: true`; `save_account/2` upserts id 1. The provider defaults to `"sbi"`; a choice shows only when more than one adapter is registered. Route `live "/services/account", PlatformLive.CentralAccount` in the platform `live_session`.
- [ ] **Step 4: Run them.** Expected: PASS.
- [ ] **Step 5: Commit** (with the spec and this plan) `feat(layanan-pusat): the operator's own SBI account`.

### Task 2: Products and harga usaha

**Files:**
- Create: `lib/zahlungs/central_services/product.ex`, `lib/zahlungs/services/pricing.ex`, `lib/zahlungs_web/live/platform_live/central_services.ex`
- Modify: `lib/zahlungs/central_services.ex`, `lib/zahlungs/services.ex` (use `Pricing`; split the catalog search), `lib/zahlungs_web/router.ex`, `lib/zahlungs_web/components/layouts.ex` (menu "Layanan pusat")
- Test: the two test files' product parts: `test/zahlungs/central_services_test.exs`, `test/zahlungs_web/live/platform_live/central_services_test.exs`

**Interfaces:**
- Produces: `Services.Pricing.margin(type, value, base)`, `Services.Pricing.round_up(price, step)`; `Services.search_provider_catalog(provider_key, query) :: {:ok, items} | {:error, :unavailable}`, which `search_catalog/2` now calls; `CentralServices.list_products(operator, opts) :: {:ok, products}` and `count_products/2` (`:category`, `:search`, `:limit`, `:offset`; search text is literal, `%` and `_` too), `get_product/2` (`:not_found`), `change_product(product, attrs)`, `create_product/2`, `update_product/3`, `delete_product/2`, `search_catalog(operator, query)`; `business_price(product) :: Decimal | nil` (nil for a bill), `business_bill_price(product, provider_total, months) :: Decimal`.

- [ ] **Step 1: Write the failing tests**
  - Prices: cost 10150 + 250 → 10400; cost 11659 + 0, rounding 100 → 11700; cost 10150 + 2.5% → 10404 (253.75 up to 254); a bill: total 102500, fee 500, 3 months → 104000, and with rounding 1000 → 104000.
  - Changeset: a blank code, a negative margin, a cost of 0 for pulsa, a percent margin for a bill (becomes `amount`), an unknown category or operator; the same code twice → "sudah ada di daftar", through the unique index.
  - `%` in the search finds only names holding `%`; deleting removes the row; the operator check covers every function.
  - Page: list with modal, harga usaha and untung; for a bill "Admin SBI Rp 2.500/bulan" and "Biaya pengelola Rp 500/bulan"; filter and search; 25 per page; the form's price follows typing; picking a catalog item fills name, code, category, operator and cost; "1500000.00" → "tulis seperti 1.500.000" and what was typed stays; delete asks first (`data-confirm`); the note "Belum dipakai untuk penjualan".
  - Existing `services_test.exs` and `services_catalog_test.exs` stay unchanged and green.
- [ ] **Step 2: Run them.** Expected: FAIL, functions undefined.
- [ ] **Step 3: Implement.** Move the arithmetic of `Services.margin/2` and `rounded/2` into `Pricing` unchanged. Routes `/platform/services`, `/new`, `/:id/edit`; `account` and `copy` come before `:id`. The form is a popup in the same LiveView.
- [ ] **Step 4: Run them, with** `test/zahlungs/services_test.exs test/zahlungs/services_catalog_test.exs test/zahlungs/services_api_test.exs`. Expected: PASS.
- [ ] **Step 5: Commit** `feat(layanan-pusat): central products and the price organizations pay`.

### Task 3: Prices from SBI

**Files:**
- Modify: `lib/zahlungs/central_services.ex`, `lib/zahlungs_web/live/platform_live/central_services.ex`
- Test: the same two test files

**Interfaces:**
- Consumes: `connection/1`, `business_price/1`, the adapter's `prices/2`.
- Produces: `price_update(operator) :: {:ok, rows} | {:error, :no_account | :unavailable | :not_platform_admin}`, rows only for what changed: `%{product, new_cost, old_price, new_price, vendor_price, status}`; `apply_price_update(operator, rows) :: {:ok, count}`.

- [ ] **Step 1: Write the failing tests**
  - A changed cost gives a row with old and new harga usaha, and saves nothing; an unchanged product gives none; a bill only changes its status; a code SBI didn't answer about gives none.
  - Applying changes cost, status and `provider_checked_at` only: a margin set after the preview stays, and a product deleted since is skipped, `{:ok, 1}` of 2.
  - Provider error → `:unavailable`, nothing changed; no account → `:no_account`.
  - Page: rows shown, "Simpan perubahan" → "2 produk diperbarui.", "Batal" changes nothing, no change → "Tidak ada perubahan harga.", error → "Harga SBI tidak bisa diambil. Coba lagi.", no account → "Isi akun SBI dulu."
- [ ] **Step 2: Run them.** Expected: FAIL.
- [ ] **Step 3: Implement.** Apply by id with `update_all` per row in one transaction, so no other column is written.
- [ ] **Step 4: Run them.** Expected: PASS.
- [ ] **Step 5: Commit** `feat(layanan-pusat): refresh the costs from SBI, seen before saved`.

### Task 4: Copy from an organization, docs

**Files:**
- Create: `lib/zahlungs_web/live/platform_live/central_copy.ex`
- Modify: `lib/zahlungs/central_services.ex`, `lib/zahlungs_web/router.ex`, `CLAUDE.md`, `docs/IA.md`, `docs/SAAS-multi-pemilik.md`
- Test: `test/zahlungs/central_services_test.exs`, `test/zahlungs_web/live/platform_live/central_copy_test.exs`

**Interfaces:**
- Produces: `copyable(operator, organization_id) :: {:ok, %{products: [Services.Product], without_code: n, already: n}} | {:error, :not_found | :not_platform_admin}`; `copy(operator, organization_id, product_ids, margins) :: {:ok, count} | {:error, :none_chosen | :changed | changeset | :not_found | :not_platform_admin}`, `margins` = `%{"margin_type", "margin_value", "price_rounding", "bill_fee"}`.

- [ ] **Step 1: Write the failing tests**
  - `copyable/2` leaves out deleted products, counts those without a code and those already central, and takes the first of two with one code.
  - `copy/4` copies name, category, operator, code, cost and the token and bill settings, with the margins given, not the organization's; bills get `bill_fee` as rupiah; the organization's rows are unchanged (compared before and after).
  - Ids of another organization, or of a product that isn't copyable any more, → `:changed`, nothing saved; no ids → `:none_chosen`; a negative margin → changeset, nothing saved.
  - Page: all ticked at first; unticking one leaves it out; ticks and typed margins survive an error; "12 produk disalin." and back to the list; the counts are named.
- [ ] **Step 2: Run them.** Expected: FAIL.
- [ ] **Step 3: Implement.** `copyable/2` is the only cross-organization read (`skip_org_id: true`); `copy/4` works it out again inside its transaction. Update the docs: the tables, the module and pages in CLAUDE.md, the menu in IA, one paragraph in SAAS.
- [ ] **Step 4: Run them.** Expected: PASS.
- [ ] **Step 5: Commit** `feat(layanan-pusat): start the list from an organization's products`.

## Closing checks

- `mix format --check-formatted` and `mix credo`: clean.
- `mix test` with no dev server running: 0 failures; keep the log until the final report.
- In the browser as superadmin, read only: list, form with its price, account page, copy page. No credentials entered; saving on the dev database needs the user's yes first.
