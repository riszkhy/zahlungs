# Metode pembayaran per organisasi — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An organization's admin chooses the payment methods it takes; new organizations start with cash only, and what is off is neither shown nor accepted.

**Architecture:** Four booleans on `organizations`, read and set through `Organizations`. The three contexts that record a payment (`Sales`, `Services`, `Customers`) refuse a method that is off with `{:error, :payment_method_off}`; the screens list only what is on. One admin page.

**Tech Stack:** Elixir 1.18, Phoenix 1.8, LiveView 1.2, Ecto + MyXQL. No new dependencies.

**Spec:** `docs/superpowers/specs/2026-12-15-metode-pembayaran-design.md`

## Global Constraints

- Methods, in this order: `"cash"` Tunai, `"qris"` QRIS, `"card"` Kartu, `"transfer"` Transfer, `"credit"` Piutang. Cash is always on.
- New organization: cash only. Existing organizations: all on (migration). Reversible.
- Error atom `:payment_method_off`; copy "Metode pembayaran ini tidak aktif. Pilih yang lain."
- Page `/admin/payment-methods`, admin only (plug and `on_mount`), menu label "Metode pembayaran", text "Berlaku di semua cabang: Kasir, Layanan, dan pelunasan piutang."
- Refunds, returns, voids and old records never check the setting.
- LiveViews call contexts only; the role comes from the database. UI text Indonesian, code and commits English: `feat(metode-pembayaran): …` ending `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- Dev DB holds real data: made-up values only in tests and docs. Stop the dev server before the full suite.

## Review Focus

1. A tablet left open while the admin turns QRIS off: the sale is refused with the copy, the cart stays, the choice is back on Tunai (Task 3).
2. Piutang turned off with debts outstanding: the repayment panel is still there and takes cash (Tasks 2, 3).
3. A QRIS sale returned after QRIS was turned off: the return works and takes nothing from the drawer (Task 2).
4. Another organization's setting never changes this one's (Task 1).
5. A request naming an unknown method (`"gopay"`) is refused, not recorded (Task 2).

---

### Task 1: The setting

**Files:**
- Create: `priv/repo/migrations/20261215100000_add_payment_methods_to_organizations.exs`
- Modify: `lib/zahlungs/organizations/organization.ex`, `lib/zahlungs/organizations.ex`, `test/support/fixtures/stores_fixtures.ex` (`organization_fixture/1` turns all four on, as existing organizations have)
- Test: `test/zahlungs/organizations_test.exs`

**Interfaces:**
- Produces: `Organizations.payment_methods(org_id) :: [String.t()]` (on, in the order above); `Organizations.set_payment_methods(%User{}, [String.t()]) :: {:ok, %Organization{}} | {:error, :not_admin}` (cash is implied, unknown names ignored); `Organizations.all_payment_methods() :: [{value, label}]`; schema fields `accepts_qris|card|transfer|credit`.

- [ ] **Step 1: Failing tests**

```elixir
# register/1 → payment_methods(org.id) == ["cash"]
# set_payment_methods(admin, ["qris", "credit", "gopay"]) → ["cash", "qris", "credit"]
# set_payment_methods(admin, []) → ["cash"]
# a cashier, and an admin struct whose database role is cashier → {:error, :not_admin}, nothing changed
# a second organization keeps its own methods
```

- [ ] **Step 2:** `mix test test/zahlungs/organizations_test.exs` — Expected: FAIL.
- [ ] **Step 3: Implement.** Columns boolean not null default false; `up` then sets all four true for every existing row; `down` drops them. Follow `set_business_type/2` for the role check and row lock.
- [ ] **Step 4:** same command — Expected: PASS.
- [ ] **Step 5: Commit** — `feat(metode-pembayaran): an organization's payment methods`

---

### Task 2: The contexts refuse what is off

**Files:**
- Modify: `lib/zahlungs/sales.ex` (`create_sale/3`), `lib/zahlungs/services.ex` (`record/3`), `lib/zahlungs/customers.ex` (`receive_payment/3`, new `any?/0`)
- Test: `test/zahlungs/sales_test.exs`, `services_test.exs`, `customers_test.exs`

**Interfaces:**
- Consumes: Task 1.
- Produces: `{:error, :payment_method_off}` from all three; `Customers.any?() :: boolean` (current organization).

- [ ] **Step 1: Failing tests** (turn methods off with `set_payment_methods/2`)

```elixir
# create_sale qris: off → {:error, :payment_method_off}, no sale, stock unchanged; on → recorded for the exact total
# create_sale credit: off → :payment_method_off; "gopay" → :payment_method_off; no method given → cash
# return_sale of a qris sale after qris was turned off → {:ok, _}, expected_cash unchanged
# record qris: off → :payment_method_off; "credit" for a service → :payment_method_off always
# receive_payment: qris off → :payment_method_off; cash works with credit off, balance goes down
```

- [ ] **Step 2:** `mix test test/zahlungs/sales_test.exs test/zahlungs/services_test.exs test/zahlungs/customers_test.exs` — Expected: FAIL.
- [ ] **Step 3: Implement.** Check before the transaction starts (a credit sale must lock its customer before any plain read inside it). Services and repayments allow the methods that are on, without `"credit"`.
- [ ] **Step 4:** same command — Expected: PASS.
- [ ] **Step 5: Commit** — `feat(metode-pembayaran): refuse a payment method that is off`

---

### Task 3: The screens

**Files:**
- Modify: `lib/zahlungs_web/live/cashier_live.ex`, `lib/zahlungs_web/live/service_live/index.ex`
- Test: `test/zahlungs_web/live/cashier_live_test.exs`, `service_live_test.exs`

**Interfaces:**
- Consumes: Tasks 1–2; both screens keep `@methods` (`[{value, label}]`), read at mount and again after `:payment_method_off`.

- [ ] **Step 1: Failing tests**

```elixir
# cashier, cash only: no name="payment_method" choice in the cart, a cash sale completes, no Piutang chip without customers
# cashier, cash only with a customer who owes: the Piutang chip is there
# cashier, all on: the five options, none disabled; a QRIS sale completes and the popup says QRIS
# cashier: QRIS picked, then turned off, confirm → the copy as error flash, cart kept, payment_method "cash", QRIS gone
# set_payment_method with a method that is off leaves the choice as it was
# services: only the methods on, never Piutang; the same refusal keeps the form
```

- [ ] **Step 2:** `mix test test/zahlungs_web/live/cashier_live_test.exs test/zahlungs_web/live/service_live_test.exs` — Expected: FAIL.
- [ ] **Step 3: Implement.** Replace `sale_method?/1` and `disabled_options`; hide the segmented choice when there is one method; the repayment form lists the same methods without Piutang.
- [ ] **Step 4:** same command — Expected: PASS.
- [ ] **Step 5: Commit** — `feat(metode-pembayaran): the screens list only what is on`

---

### Task 4: The admin page, landing copy, docs

**Files:**
- Create: `lib/zahlungs_web/live/payment_method_live.ex`
- Modify: `lib/zahlungs_web/router.ex`, `lib/zahlungs_web/components/layouts.ex`, `lib/zahlungs_web/controllers/page_html/index.html.heex`, `CLAUDE.md`, `docs/IA.md`
- Test: `test/zahlungs_web/live/payment_method_live_test.exs`, `test/zahlungs_web/controllers/page_controller_test.exs`

**Interfaces:**
- Consumes: Task 1. Event `"save"` with `%{"methods" => [values]}` (absent when nothing is ticked).

- [ ] **Step 1: Failing tests**

```elixir
# guest → log in; cashier → "/"; admin → 200, linked from the menu
# Tunai ticked and disabled; the others show the saved state; hints as in the spec
# save %{"methods" => ["qris"]} → payment_methods == ["cash", "qris"], flash "Metode pembayaran disimpan."
# save %{} → ["cash"]
# landing: "QRIS, kartu, dan transfer bisa dicatat setelah diaktifkan", still "tidak diproses"
```

- [ ] **Step 2:** `mix test test/zahlungs_web/live/payment_method_live_test.exs test/zahlungs_web/controllers/page_controller_test.exs` — Expected: FAIL.
- [ ] **Step 3: Implement** with MD3 tokens and `MdComponents`. Hints: Tunai "Selalu aktif", QRIS "Dicatat saja; uang masuk lewat QRIS toko Anda", Kartu "Dicatat saja, lewat mesin EDC toko Anda", Transfer "Dicatat saja", Piutang "Kasbon pelanggan, hanya di Kasir. Mematikannya tidak menghapus utang yang ada."
- [ ] **Step 4:** same command, then (dev server stopped) `mix compile --warnings-as-errors && mix format --check-formatted && mix credo && mix test` — Expected: PASS, credo no issues.
- [ ] **Step 5: Commit** — `feat(metode-pembayaran): the admin chooses the payment methods`
