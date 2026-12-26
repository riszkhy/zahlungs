# Terlaris hari ini Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An admin's Home in a coffee store shows the top 5 sellers of today.

**Architecture:** `Home.admin_overview/2` gains `top_today` from the existing `Sales.top_products/4` (or `nil` outside coffee); `HomeLive` renders it.

**Tech Stack:** Phoenix 1.8 / LiveView 1.2, Ecto + MySQL.

**Spec:** `docs/superpowers/specs/2026-12-18-menu-terlaris-design.md`

## Global Constraints

- Copy (exact): "Terlaris hari ini", "N×", "Lihat laporan →", "Belum ada penjualan hari ini."
- Section id `top-today`; link `/reports/sales`; at most 5 rows.
- Coffee = `Stores.business_type(scope.store) == "coffee"`, or on all stores `scope.organization.business_type == "coffee"`.
- Made-up names in tests (Kopi Susu, Budi); `async: false` for tests that write tables.

## Review Focus

- A returned or voided sale must not count (test in Task 1).
- Another store's sales must not show when one store is picked (test in Task 1).
- Retail admin: no section at all (test in Task 2).
- A product deleted (soft) after selling still shows by name, no crash (Task 2 renders a nil name as "-").

---

### Task 1: `top_today` in the admin overview

**Files:**
- Modify: `lib/zahlungs/home.ex`
- Test: `test/zahlungs/home_test.exs`

**Interfaces:**
- Consumes: `Sales.top_products(scope, date, date, 5)` → `[%{name, quantity, revenue}]`.
- Produces: `admin_overview/2` key `top_today :: [%{name, quantity, revenue}] | nil` (`nil` when not coffee).

- [ ] **Step 1: Failing tests** in `home_test.exs` (use the file's `cashier_in/1` helper and its existing sale helper; read the file for how sales are made):
  - `"top_today is nil outside a coffee store"`: `Home.admin_overview(store_scope()).top_today == nil` for the default (retail) store.
  - `"top_today lists a coffee store's best sellers of today, most sold first"`: coffee store, sell product A ×3 and B ×1 → `[%{name: a, quantity: 3}, %{name: b, quantity: 1}]` (names and quantities), not including a sale of another coffee store of the org.
  - `"a returned sale doesn't count"`: sell A ×2, return it → `top_today == []`.
- [ ] **Step 2:** `mix test test/zahlungs/home_test.exs` — Expected: the 3 new tests fail (no `:top_today` key).
- [ ] **Step 3:** Implement: `top_today: if(coffee?(scope), do: Sales.top_products(scope, today, today, 5))` with `today = LocalTime.today(scope.store)`; private `coffee?/1` per Global Constraints. Update the doc.
- [ ] **Step 4:** run the file — Expected: 0 failures.
- [ ] **Step 5:** Commit `feat(menu-terlaris): today's best sellers for a coffee store's admin`.

### Task 2: The section on Home

**Files:**
- Modify: `lib/zahlungs_web/live/home_live.ex`, `CLAUDE.md` (`home.ex` bullet), `docs/IA.md` (`/home` admin list)
- Test: `test/zahlungs_web/live/home_kedai_test.exs`

**Interfaces:**
- Consumes: `@overview.top_today`.

- [ ] **Step 1: Failing tests** (admin whose store is the coffee store, `get(conn, "/home")`):
  - `"a coffee admin sees today's best sellers"`: one sale of the menu item ×2 (cashier on shift: `Sales.create_sale/3`) → `section(html, "top-today")` contains "Terlaris hari ini", "Kopi Susu", "2×", `href="/reports/sales"`.
  - `"no sale yet"`: → contains "Belum ada penjualan hari ini."
  - `"a retail admin has no such section"`: `ctx.admin` (default store) → no `id="top-today"`.
- [ ] **Step 2:** run `home_kedai_test.exs` — Expected: these fail.
- [ ] **Step 3:** Render the section in the admin overview component after "Shift yang masih buka", only when `@overview.top_today` is a list; name `row.name || "-"`, `"#{row.quantity}×"`, `format_money(row.revenue)`.
- [ ] **Step 4:** run `home_kedai_test.exs`, `home_live_test.exs` — Expected: 0 failures. Update CLAUDE.md and docs/IA.md.
- [ ] **Step 5:** Commit `feat(menu-terlaris): show today's best sellers on a coffee admin's home`.

## Closing checks

- `mix format --check-formatted` — Expected: no output.
- `mix credo` — Expected: no issues.
- Stop the dev server, then `mix test` — Expected: 0 failures.
