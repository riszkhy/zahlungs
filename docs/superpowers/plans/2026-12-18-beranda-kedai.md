# Beranda kedai Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Home shows waiting table orders under "Perlu tindakan" and gives a cashier shortcuts that fit their store.

**Architecture:** One read in `TableOrders` (`waiting/2`, one aggregate query) feeds `Home.admin_overview/2` and the cashier's shortcuts. `/cashier?pesanan=1` opens the table orders panel. Home subscribes to the table order topic of the stores it shows and recounts on change.

**Tech Stack:** Phoenix 1.8 / LiveView 1.2, Ecto + MySQL.

**Spec:** `docs/superpowers/specs/2026-12-18-beranda-kedai-design.md`

## Global Constraints

- Copy (Indonesian, exact): "Pesanan meja menunggu", "· terlama N mnt" (N via `HomeLive.duration_label/1`), "Pesanan meja (N)", "Penjualan".
- Waiting = `table_orders.status == "new"`; long wait = oldest > 600 seconds.
- Links: `/cashier?pesanan=1` for both the action row and the shortcut.
- Deposit rule: `Deposits.active_account?(store.deposit_account_id)`.
- Tests that place table orders are `async: false` (gap locks on `dining_tables`).
- Contexts only from the web layer; no new dependencies; made-up names in tests (Budi, Sari, Kedai Contoh).

## Review Focus

- Admin on "Semua toko": the count covers every store of the organization, never another organization's (test in Task 1).
- A retail store never shows the table orders row or shortcut, even with 0 (tests in Tasks 2 and 3).
- A store whose deposit account was deactivated: no Layanan shortcuts (test in Task 2).
- `?pesanan=1` on a retail store or without a shift must not crash `/cashier` (test in Task 2).
- An order taken by a cashier (status `taken`) no longer counts (test in Task 1).

---

### Task 1: `TableOrders.waiting/2` and the admin overview

**Files:**
- Modify: `lib/zahlungs/table_orders.ex`, `lib/zahlungs/home.ex`
- Test: `test/zahlungs/table_orders_test.exs` (async: false; reuses its setup: coffee `store`, tables `one`/`two`, `cashier` on shift, `menu`)

**Interfaces:**
- Produces: `TableOrders.waiting(%Scope{}, now :: NaiveDateTime.t() \\ NaiveDateTime.utc_now()) :: %{count: non_neg_integer, oldest_seconds: non_neg_integer | nil}` — `new` orders of `Scope.store_id/1`'s store, or of `Stores.store_ids/0` when nil; one query (`count` + `min(inserted_at)`).
- Produces: `Home.admin_overview/2` gains action key `table_orders` as the FIRST entry of `actions` (count), and top-level `table_orders_oldest: seconds | nil`.

- [ ] **Step 1: Failing tests** in `describe "waiting/2"`:
  - `"counts the new orders of the scope's store and the oldest wait"`: place two orders; set the first's `inserted_at` to `now - 900 s` with `Repo.update_all`; `assert %{count: 2, oldest_seconds: 900} = TableOrders.waiting(store_scope(ctx.store), now)` (`now` = `NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)`).
  - `"a taken order no longer waits"`: place one, `TableOrders.take(ctx.cashier, order.id)` → `%{count: 0, oldest_seconds: nil}`.
  - `"all stores counts every store of the organization, not another's"`: second coffee store of the same org with an order + `organization_fixture/1` + `in_org/2` with a coffee store and an order there; admin scope with store nil → count is 2 (only own org's).
  - `"the admin overview lists table orders first"`: `Home.admin_overview(Scope.for_user(admin, ctx.store), now)` → `hd(actions) == {:table_orders, 1}` and `table_orders_oldest` is an integer.
- [ ] **Step 2:** `mix test test/zahlungs/table_orders_test.exs` — Expected: the 4 new tests fail (`waiting/2` undefined / no `:table_orders` key).
- [ ] **Step 3:** Implement `waiting/2` and extend `admin_overview/2` (doc updated).
- [ ] **Step 4:** `mix test test/zahlungs/table_orders_test.exs test/zahlungs/home_test.exs` — Expected: 0 failures (home_test's action-order test updated to start with `:table_orders` if it asserts the full key list).
- [ ] **Step 5:** Commit `feat(beranda-kedai): count the waiting table orders`.

### Task 2: Cashier shortcuts and `/cashier?pesanan=1`

**Files:**
- Modify: `lib/zahlungs_web/live/home_live.ex`, `lib/zahlungs_web/live/cashier_live.ex`
- Test: create `test/zahlungs_web/live/home_kedai_test.exs` (ConnCase, async: false); add to `test/zahlungs_web/live/cashier_table_orders_test.exs`

**Interfaces:**
- Consumes: `TableOrders.waiting/2`, `Stores.business_type/1`, `Deposits.active_account?/1`; fixtures `coffee_store_fixture/1`, `deposit_account_fixture/1`, `ServicesFixtures.assign_account/2`.
- Produces: `HomeLive` assigns `:table_orders_waiting` (integer, cashier and admin) and `:shortcuts` (list of `{label, path}`), and private `cashier_shortcuts(store, waiting)`.

- [ ] **Step 1: Failing tests** (shortcut labels read from `<nav id="cashier-shortcuts">` via `get(conn, ~p"/home")` with `log_in_user`):
  - `"a coffee cashier without a deposit account: Kasir, Pesanan meja (1), Penjualan"` (one order placed): labels exactly in that order; links `/cashier?pesanan=1` and `/sales`; no "Layanan".
  - `"a coffee cashier whose store has a deposit account also gets the services"`: Kasir, Pesanan meja (0), Layanan, Riwayat layanan, Komisi saya.
  - `"a retail cashier without a deposit account: Kasir, Penjualan"` (default store).
  - `"a deactivated deposit account counts as none"`: assign an account then `Deposits.update_account(account, %{active: false})` → Penjualan, no Layanan.
  - cashier_table_orders_test: `"?pesanan=1 opens the table orders panel"`: `mount_live(CashierLive, cashier, params: %{"pesanan" => "1"})` → `socket.assigns.table_orders_open`; and `"?pesanan=1 on a retail store does nothing"`: a retail cashier on shift → mounts, `table_orders_open` false.
- [ ] **Step 2:** run both files — Expected: the new tests fail.
- [ ] **Step 3:** Implement: `cashier_shortcuts/2` per spec order; `CashierLive.mount/3` sets `table_orders_open: params["pesanan"] == "1" and business_type == "coffee" and shift present` (after the shift is loaded).
- [ ] **Step 4:** run both files plus `test/zahlungs_web/live/home_live_test.exs` — Expected: 0 failures (update the existing cashier-shortcuts test there to the retail-without-deposit list).
- [ ] **Step 5:** Commit `feat(beranda-kedai): shortcuts that fit the cashier's store`.

### Task 3: Admin row and live counts

**Files:**
- Modify: `lib/zahlungs_web/live/home_live.ex`
- Test: `test/zahlungs_web/live/home_kedai_test.exs`

**Interfaces:**
- Consumes: `overview.actions[:table_orders]`, `overview.table_orders_oldest`, `TableOrders.subscribe/1`, `Stores.store_ids/0`.
- Produces: `action_row(:table_orders) -> {"Pesanan meja menunggu", "/cashier?pesanan=1"}`; `handle_info({:table_orders_changed, _}, socket)`.

- [ ] **Step 1: Failing tests:**
  - `"admin sees waiting table orders first in Perlu tindakan"`: admin with store = coffee store, one order → `section(html, "needs-action")` contains "Pesanan meja menunggu", the count, `href="/cashier?pesanan=1"`, and it comes before "Shift terbuka" text if present; no "terlama".
  - `"a long wait shows the oldest"`: order's `inserted_at` moved 15 min back → contains "terlama 15 mnt".
  - `"a retail store never shows the row"`: admin on default store → no "Pesanan meja".
  - `"the counts follow new orders"` (LiveDriver, `connected: true`): mount cashier's Home in the coffee store, place an order, `assert_receive {:table_orders_changed, id}`, then `info(socket, msg)` → `socket.assigns.table_orders_waiting == 1`; same for an admin's overview action count.
- [ ] **Step 2:** run `home_kedai_test.exs` — Expected: these fail.
- [ ] **Step 3:** Implement the row (with "· terlama #{duration_label(s)}" when `s > 600`), the subscription in `mount` when `connected?/1` (scope's store id, or `Stores.store_ids/0` for an admin on all stores; a cashier only when their store is coffee), and `handle_info` that recounts (`TableOrders.waiting/2`; for an admin, replace the `:table_orders` action count and `table_orders_oldest` in `@overview`, not the whole overview).
- [ ] **Step 4:** run `home_kedai_test.exs`, `home_live_test.exs`, `home_test.exs` — Expected: 0 failures. Update `HomeLive` moduledoc (role-based layout, table orders) and `CLAUDE.md`'s `home.ex` bullet and `docs/IA.md` `/home` section.
- [ ] **Step 5:** Commit `feat(beranda-kedai): waiting table orders on an admin's home, kept current`.

## Closing checks

- `mix format --check-formatted` — Expected: no output.
- `mix credo` — Expected: no issues.
- Stop the dev server, then `mix test` — Expected: 0 failures.
