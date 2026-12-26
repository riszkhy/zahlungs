# Beranda per peran Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** `/home` shows an admin today's sales (per store on "Semua toko"), a "Perlu tindakan" list and the open shifts, and shows a cashier their shift, big shortcuts and one sales line.

**Architecture:** A new context `Zahlungs.Home` gathers the admin's figures from existing contexts with a fixed number of queries (three small helpers are added to `Sales`, `Shifts`, `Services`). `ZahlungsWeb.HomeLive` picks the admin or cashier layout from the role and only renders.

**Tech Stack:** Phoenix 1.8, LiveView 1.2, Ecto/MyXQL, ExUnit (`get/2` for page tests).

**Spec:** `docs/superpowers/specs/2026-12-17-beranda-per-peran-design.md`

## Global Constraints

- Per-store figures go through the scope: `Scope.store_id/1`, and `Stores.store_ids/0` for "Semua toko"; never a `store_id` from params.
- No N+1: the number of queries does not grow with the number of stores, shifts or services.
- No live updates (PubSub); figures are read at mount.
- A cashier never sees organization figures (receivables, reviews, other stores) or the Perlu tindakan list.
- UI text Indonesian; tap targets of the cashier shortcuts ≥ 48 px (`min-h-12`).
- "Shift terbuka lebih dari 24 jam": `NaiveDateTime.diff(now, shift.opened_at) > 24 * 3600`, `now` in UTC.
- Tests: the dev and test DB may be shared — look rows up by id, compare organization-wide counts before/after, don't assert a table is empty.

## Review Focus

1. A store whose clock differs from the default (`stores.utc_offset_hours`): its "today" in `sales_today_by_store/1` must use its own day range — Task 1 test "each store's day on its own clock".
2. A store with no sale today must still appear with Rp 0 on "Semua toko" — Task 1 test "every active store, Rp 0 included".
3. An admin's view of one store must not count another store's shifts, refunds or reviews — Task 1 test "one store's figures only".
4. A shift opened exactly 24 h ago is not yet "lebih dari 24 jam" — Task 1 test "the 24 hour line".
5. A cashier must not get the admin sections even when they exist for the store — Task 3 test "a cashier never sees the admin sections".

---

### Task 1: The admin's figures (`Zahlungs.Home`)

**Files:**
- Create: `lib/zahlungs/home.ex`
- Modify: `lib/zahlungs/sales.ex`, `lib/zahlungs/shifts.ex`, `lib/zahlungs/services.ex`
- Test: `test/zahlungs/home_test.exs`

**Interfaces:**
- Produces:
  - `Sales.sales_today_by_store(%Scope{}) :: [%{store: %Store{}, total: Decimal.t(), count: non_neg_integer}]` — every **active** store of the scope (just the scope's store when it has one), ordered by name, each store's today on its own clock (`LocalTime.today(store)`, `LocalTime.day_range(d, d, store)`), completed sales only. One query: a dynamic `OR` of `(store_id == ^id and inserted_at between ^start and ^finish)` per store, `group_by: s.store_id`.
  - `Shifts.list_open_shifts(%Scope{}) :: [%Shift{}]` — `status == "open"`, scope's store(s) (`for_store/2`), preload `[:user, :store]`, `order_by: [asc: :opened_at, asc: :id]`.
  - `Services.count_in_review(%Scope{}) :: non_neg_integer` — services of the scope's store(s) with `review_reason` not nil.
  - `Home.admin_overview(%Scope{}, now :: NaiveDateTime.t() \\ NaiveDateTime.utc_now()) :: %{sales_today: %{total: Decimal.t(), count: integer}, sales_by_store: [row] | nil, actions: keyword, open_shifts: [%{shift: %Shift{}, seconds: integer, long?: boolean}]}`
    - `sales_today`: `Sales.sales_summary_today/1`.
    - `sales_by_store`: `Sales.sales_today_by_store/1` when `scope.store == nil`, else `nil`.
    - `actions`: exactly these keys in this order, zero counts included (the page hides them): `long_shifts:` (open shifts with `long?`), `refunds_due:` (`length(Services.list_refunds_due(scope))`), `in_review:` (`Services.count_in_review/1`), `overdue_receivables:` (`length(Customers.receivables_report(overdue_only: true).rows)`), `low_stock:` (`Catalog.count_low_stock_products(scope, 5)`).
    - `open_shifts`: `Shifts.list_open_shifts/1`, `seconds = NaiveDateTime.diff(now, opened_at)`, `long? = seconds > 86_400`.

- [ ] **Step 1: Write the failing tests** in `test/zahlungs/home_test.exs` (`use Zahlungs.DataCase, async: true`; fixtures from Accounts, Catalog, Shifts, Stores, Services, Customers):
  - "sums today's sales of the store": a cashier on shift sells 2 × Rp 1.000 → `admin_overview(store_scope()).sales_today.total == Decimal.new("2000")`, `count == 1`; `sales_by_store == nil`.
  - "every active store, Rp 0 included": on `all_stores_scope(admin)`, the default store (with a sale) and a new `store_fixture()` (none) both appear in `sales_by_store`, the new one with total `Decimal.new(0)` and count 0; an inactive store does not appear.
  - "each store's day on its own clock": a store with `utc_offset_hours: -10`, `{start, _} = LocalTime.day_range(today, today, store)` with `today = LocalTime.today(store)`; two sales in it, one moved (via `Repo.update_all`) to `start − 60 s`, one to `start + 60 s` → that store's row has count 1.
  - "one store's figures only": a second store with an open shift, a refund-due service and a service in review; `admin_overview(store_scope())` has `long_shifts`, `refunds_due`, `in_review` of the default store only (set the service fields with `Repo.update_all`: refund due = `status: "failed", channel: "api", refunded_at: nil`; in review = `review_reason: "uji"`).
  - "the 24 hour line": with `now` passed in, a shift opened `now − 86_400 s` has `long? == false`, one opened `now − 86_401 s` has `long? == true`, and `actions[:long_shifts]` counts only the second.
  - "overdue receivables count customers": `before = admin_overview(...).actions[:overdue_receivables]`; a credit sale (as in `customers_test.exs` `credit/5`) whose `due_date` is moved 3 days into the past → count is `before + 1`.
  - "actions keep their order": `Keyword.keys(overview.actions) == [:long_shifts, :refunds_due, :in_review, :overdue_receivables, :low_stock]`.

- [ ] **Step 2: Run** `mix test test/zahlungs/home_test.exs` — Expected: FAIL, `Zahlungs.Home` undefined.

- [ ] **Step 3: Implement** the three helpers and `Zahlungs.Home` as in Interfaces (moduledoc: what an admin's home is made of, and that it reads, never writes).

- [ ] **Step 4: Run** `mix test test/zahlungs/home_test.exs test/zahlungs/sales_test.exs test/zahlungs/shifts_test.exs` — Expected: PASS.

- [ ] **Step 5: Commit** `feat(beranda-per-peran): the admin's figures for home`.

### Task 2: The admin's home

**Files:**
- Modify: `lib/zahlungs_web/live/home_live.ex`
- Test: `test/zahlungs_web/live/home_live_test.exs`

**Interfaces:**
- Consumes: `Home.admin_overview/1` (Task 1).
- Labels and links of `actions` (in the LiveView, one function `action_row(key)`):
  `long_shifts` → "Shift terbuka lebih dari 24 jam", `/shifts`; `refunds_due` → "Layanan menunggu dikembalikan", `/services`; `in_review` → "Layanan perlu keputusan admin", `/admin/deposits`; `overdue_receivables` → "Pelanggan dengan piutang lewat jatuh tempo", `/reports/receivables?overdue=true`; `low_stock` → "Produk stok menipis", `/reports/stock`.

Admin page, top to bottom: greeting + store; shift card (unchanged); `<section id="sales-today">` "Penjualan hari ini" (total, "N transaksi", and when `sales_by_store` is a list a `<table>` of Toko / Total / Transaksi); `<section id="needs-action">` "Perlu tindakan" (one `<a>` per action with count > 0: count + label, href as above; none → "Tidak ada yang perlu diurus."); `<section id="open-shifts">` "Shift yang masih buka" (per shift a link to `/shifts/:id`: cashier name or email, store name, "sejak" local time via `LocalTime` with the shift's store, duration as the shift card does; `long?` rows get the text "lebih dari 24 jam"; none → "Tidak ada shift yang buka."); then the small cards Produk aktif / Kategori, the low stock list (unchanged), the payment-methods hint, the admin shortcuts. The admin no longer gets the four big stat cards (`card-low-stock` and `card-sales` move into the sections above).

- [ ] **Step 1: Write the failing tests** (replace the admin assertions of "the summary cards lead to the screens behind them" that this layout removes):
  - "an admin's home has today's sales, what needs doing and the open shifts": admin, one long shift in the store (`opened_at` moved back 2 days) → page has `id="sales-today"`, `id="needs-action"` with `href="/shifts"` and "Shift terbuka lebih dari 24 jam", `id="open-shifts"` with `href="/shifts/#{id}"` and "lebih dari 24 jam".
  - "nothing to do says so": admin in a fresh store with no shifts, no low stock → `needs-action` contains "Tidak ada yang perlu diurus." and `open-shifts` contains "Tidak ada shift yang buka."
  - "all stores lists each store's sales": admin with `store_id: "all"` session and a second store → `sales-today` contains both store names.
  - "overdue receivables link to the filtered report": one overdue credit sale → `href="/reports/receivables?overdue=true"`.

- [ ] **Step 2: Run** `mix test test/zahlungs_web/live/home_live_test.exs` — Expected: the new tests FAIL.
- [ ] **Step 3: Implement** in `home_live.ex` (assign `overview` only for admins; keep `low_stock_products`).
- [ ] **Step 4: Run** `mix test test/zahlungs_web/live/home_live_test.exs` — Expected: PASS.
- [ ] **Step 5: Commit** `feat(beranda-per-peran): what an admin sees on home`.

### Task 3: The cashier's home, and the docs

**Files:**
- Modify: `lib/zahlungs_web/live/home_live.ex`, `CLAUDE.md`, `docs/IA.md`
- Test: `test/zahlungs_web/live/home_live_test.exs`

Cashier page: greeting + shift card (unchanged); `<nav id="cashier-shortcuts">` four links Kasir `/cashier`, Layanan `/services`, Riwayat layanan `/services/history`, Komisi saya `/commissions`, each `min-h-12`; one line `<p id="store-sales">` "Penjualan toko hari ini: {money} · N transaksi"; nothing else from the admin page (no stat cards, no low stock, no Perlu tindakan, no shortcuts chips). Mount reads for a cashier only the shift and `Sales.sales_summary_today/1` (no catalog counts).

- [ ] **Step 1: Write the failing tests**:
  - "a cashier gets big shortcuts and one sales line": four hrefs inside `cashier-shortcuts`; `store-sales` has "Penjualan toko hari ini" and "transaksi".
  - "a cashier never sees the admin sections": with a long shift and a low stock product in the store, a cashier's page has none of `id="needs-action"`, `id="open-shifts"`, `id="sales-today"`, `id="card-products"`, `id="card-low-stock"`, `id="low-stock-list"`.
  - Update the existing cashier assertions that expected the old cards (`card-products`, `card-sales`, `card-low-stock`, "Produk aktif", "Stok menipis") so they check the admin's page instead or are removed.
- [ ] **Step 2: Run** `mix test test/zahlungs_web/live/home_live_test.exs` — Expected: the new tests FAIL.
- [ ] **Step 3: Implement**; update `CLAUDE.md` (a short **Home** bullet under Architecture: `Zahlungs.Home.admin_overview/2`, what the admin and the cashier see) and `docs/IA.md` (`/home` section: per role).
- [ ] **Step 4: Run** `mix test test/zahlungs_web/live/home_live_test.exs test/zahlungs/home_test.exs` then `mix format --check-formatted` and `mix credo` — Expected: PASS, formatted, no issues.
- [ ] **Step 5: Commit** `feat(beranda-per-peran): what a cashier sees on home`.

## Finish

- Stop the dev server; `mix test` — Expected: 0 failures.
- Look at `/home` as admin in the browser pane (read only).
