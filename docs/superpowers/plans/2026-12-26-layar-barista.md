# Layar barista Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A coffee store's paid orders appear by themselves, numbered, on a screen where the barista marks them done.

**Architecture:** `Sales.create_sale/3` writes a `barista_orders` row, with a number from a per-store counter, as the last step of its own transaction. `Zahlungs.Barista` reads those rows with their sale; `BaristaLive` shows them and follows a PubSub topic. Nothing of the order is copied: cards read the sale's items.

**Tech Stack:** Elixir, Phoenix LiveView, Ecto on MariaDB (`innodb_snapshot_isolation` on). No new dependency.

**Spec:** `docs/superpowers/specs/2026-12-26-layar-barista-design.md`

## Global Constraints

- Coffee stores only; a retail store sees no change in the cashier screen, receipts or menu.
- Only Menu lines are shown (`sale_items.stocked == false`), never Goods.
- One card per order, one tap; 12 hours from payment; 10 last finished.
- The store comes from the scope, never from params; other stores' ids change nothing.
- No sale without its card, no card without its sale; a sale is never recorded twice.
- Texts in Indonesian, code and commits in English; MD3 components (`ZahlungsWeb.MdComponents`).
- Times through `Zahlungs.LocalTime`; tests use made-up names.

## Review Focus

1. Two cashiers paying at the same moment: both succeed, different numbers, stock taken once (Task 1, concurrency test).
2. Selesai pressed twice, or on two tablets: the second does nothing and shows no error (Task 2).
3. An admin whose navbar says "Semua toko", or a store turned back to retail: a sentence, not a crash (Task 3).
4. A screen left open for hours: minutes go on and old cards leave without a reload (Task 3).
5. A menu item deleted or renamed after it was sold: the card still names it (Task 2).

---

### Task 1: A sale puts its order in the queue

**Files:**
- Create: `priv/repo/migrations/20261226120000_create_barista_orders.exs`, `lib/zahlungs/barista.ex`, `lib/zahlungs/barista/order.ex`
- Modify: `lib/zahlungs/sales.ex`, `lib/zahlungs/sales/sale.ex`
- Test: `test/zahlungs/barista_test.exs`, `test/zahlungs/barista_concurrency_test.exs`

**Interfaces:**
- Consumes: `Repo.retry_transaction/1`, `LocalTime.today/1`, `coffee_store_fixture/1`, `menu_fixture/1`, `user_on_shift_fixture/1`.
- Produces: `Barista.enqueue(sale, store, today \\ LocalTime.today(store)) :: {:ok, %Barista.Order{}}` (inside the sale's transaction); `Barista.subscribe(store_id)`; `Barista.changed(store_id)` → `{:barista_changed, store_id}` on `"barista:store:<id>"`; `Order` with `number`, `day`, `status` (`"waiting"` | `"done"`), `done_at`, `done_by_id`, `sale_id`, `store_id`; `Sale` `has_one :barista_order`, preloaded by `create_sale/3` and `get_sale!/2`.

- [ ] **Step 1: Failing tests** (`barista_test.exs`)
  - two sales with a menu item → `sale.barista_order.number` 1, then 2; another coffee store starts at 1.
  - a coffee sale of goods only, and a retail sale → `barista_order == nil`, and the next menu sale still gets 1.
  - menu + goods with too little stock → `{:error, _}`, no `barista_orders` row, the next sale gets 1.
  - a table order's sale and a credit sale get a number.
  - `enqueue(sale, store, ~D[2026-12-27])` after numbers of `~D[2026-12-26]` → 1; stores at UTC+14 and UTC−11 each get `day == LocalTime.today(store)`.
  - subscribed: `create_sale/3`, `void_sale/3` and `return_sale/2` each send `{:barista_changed, store_id}`; a refused sale sends nothing.
- [ ] **Step 2: Run** `mix test test/zahlungs/barista_test.exs` — Expected: FAIL, `barista_order` is not a field.
- [ ] **Step 3: Migration and schema**
  - `barista_orders`: `store_id` and `sale_id` → delete_all, not null; `number` integer, `day` date, not null; `status` string 8, default `"waiting"`; `done_at` naive_datetime; `done_by_id` → nilify_all; timestamps; unique `[sale_id]`; index `[store_id, status, inserted_at]`.
  - `barista_counters`: **primary key `store_id`** → delete_all, `day` date, `last` integer. A duplicate primary key locks only its row; a separate unique index would lock the gap beside it, and other stores' sales would wait.
- [ ] **Step 4: Implement `enqueue/3`** — the counter in one statement, `last` before `day` because MariaDB assigns from left to right, then read `last` back:

```sql
INSERT INTO barista_counters (store_id, day, last) VALUES (?, ?, 1)
ON DUPLICATE KEY UPDATE last = IF(day = VALUES(day), last + 1, 1), day = VALUES(day)
```

- [ ] **Step 5: `Sales`** — a last `Multi.run(:barista, …)` in `do_create_sale/3`, only when an item has `kind == "menu"`; run the multi with `Repo.retry_transaction/1` instead of `Repo.transaction/1`; `Barista.changed/1` after commit, there and in `return_sale/2` and `void_sale/3`.
- [ ] **Step 6: Run** with `test/zahlungs/sales_test.exs test/zahlungs/sales_options_test.exs test/zahlungs/table_orders_test.exs` — Expected: PASS.
- [ ] **Step 7: Concurrency test** (`async: false`, real commits like `services_central_concurrency_test.exs`, its own organization deleted afterwards): 4 cashiers of one coffee store, each selling 3 times in their own process, every sale 1 menu item + 1 of the same goods with stock 50 → 12 `{:ok, _}`, numbers exactly `1..12`, 12 sales, stock 38. Then with `Repo.transaction/1` put back for one run — Expected: FAIL with error 1020 (the retry is what makes it pass); restore — Expected: PASS.
- [ ] **Step 8: Migration down and up** on the test database — Expected: both succeed.
- [ ] **Step 9: Commit** `feat(layar-barista): paid menu orders get a queue number`.

### Task 2: What the barista sees and does

**Files:**
- Modify: `lib/zahlungs/barista.ex`
- Test: `test/zahlungs/barista_test.exs`

**Interfaces:**
- Consumes: Task 1.
- Produces: `Barista.list(scope, now \\ NaiveDateTime.utc_now()) :: %{waiting: [%Order{}], done: [%Order{}]}`, each with `sale` and its menu `items` (`product`, `options`); `Barista.cancelled?(order)` (the sale isn't `completed`); `Barista.finish(scope, id) :: :ok`; `Barista.undo(scope, id) :: :ok`; ids are integers or text. All take a scope with a store.

- [ ] **Step 1: Failing tests**
  - `waiting` oldest first; an order of menu + goods has only the menu lines, in cart order, with options and note.
  - `finish/2` moves it to `done` with `done_at` and `done_by_id`; again, or with `"abc"`, `"99999999999999999999"`, another store's or another organization's id → `:ok`, nothing changed, nothing broadcast. A real change broadcasts once.
  - `undo/2` puts it back in its old place; of a cancelled sale → `:ok`, stays done.
  - a voided or returned sale: waiting → still in `waiting`, `cancelled?`; `finish/2` takes it away and it isn't in `done`; voided after being finished → not in `done`.
  - 11 finished → the 10 last by `done_at`; an order from 12 h 1 min ago is in neither list, 11 h 59 min is; closing the shift keeps both lists.
  - a soft-deleted menu item is still named.
- [ ] **Step 2: Run** — Expected: FAIL, `list/1` undefined. **Step 3: Implement** (guarded `update_all` on store, id and status, broadcast when a row changed). **Step 4: Run** — Expected: PASS.
- [ ] **Step 5: Commit** `feat(layar-barista): list, finish and put back orders`.

### Task 3: The screen

**Files:**
- Create: `lib/zahlungs_web/live/barista_live.ex`
- Modify: `lib/zahlungs_web/router.ex` (authenticated `live_session`), `assets/js/app.js`
- Test: `test/zahlungs_web/live/barista_live_test.exs`

**Interfaces:**
- Consumes: Task 2; `Hooks.Beeper` (`push_event(socket, "beep", %{type: "ok"})`); `CoreComponents.item_choice/1`; `Stores.business_type/1`.
- Produces: `/barista`; events `finish`, `undo` (`%{"id" => id}`), `sound`; `Hooks.SoundButton`.

- [ ] **Step 1: Failing tests**
  - access: a guest → log in; a cashier and an admin of a coffee store → 200; a superadmin → `/platform/organizations`.
  - an admin on "Semua toko" → "Pilih satu toko dulu"; a retail store → "khusus cabang kedai kopi"; neither shows cards nor fails on `finish` or a tick.
  - a card shows the number, "Meja 3 · Sari", "6 menit" ("baru saja" under one minute), "2×", the name, options and note, and "Selesai"; a name and note with `<b>` are escaped; no card → "Belum ada pesanan."
  - `finish` moves it to "Baru selesai" with "Kembalikan"; `undo` back; a cancelled one says "Dibatalkan" with "Tutup" and no "Selesai".
  - `{:barista_changed, id}` with a new order → a `beep` event; after a finish, an undo, a void, or at mount → none. The page title counts the waiting, "(2) Layar barista", without a number at zero.
  - `:tick` with an order grown older than 12 hours → gone.
- [ ] **Step 2: Run** — Expected: FAIL, no route. **Step 3: Implement**
  - cards in a grid of 1, 2, 3 and 4 columns by width; the number in `text-headline-*`; buttons at least 48 px high; ids `barista-<id>`; a 30-second tick.
  - a new order is one whose id this screen hasn't seen; seen ids start with those at mount.
  - offline line: hidden, `phx-disconnected={JS.show(...)}`, `phx-connected={JS.hide(...)}`, "Terputus, menyambung lagi…".
  - `SoundButton` in a `phx-update="ignore"` wrapper: hidden when `navigator.userActivation?.hasBeenActive`, and from the first `click` anywhere; its own click pushes `sound`, answered with a beep.
- [ ] **Step 4: Run** — Expected: PASS. **Step 5: Commit** `feat(layar-barista): the barista screen`.

### Task 4: The number elsewhere, the way in, the docs

**Files:**
- Modify: `lib/zahlungs_web/controllers/receipt_html/show.html.heex`, `lib/zahlungs_web/components/core_components.ex` (`sale_receipt/1`), `lib/zahlungs_web/live/cashier_live.ex` (popup after paying), `lib/zahlungs_web/components/layouts.ex`, `lib/zahlungs_web/live/home_live.ex`, `CLAUDE.md`, `docs/IA.md`, `docs/DEPLOYMENT.md` if it lists migrations
- Test: `test/zahlungs_web/controllers/receipt_barista_test.exs`, `test/zahlungs_web/live/home_kedai_test.exs`

**Interfaces:**
- Consumes: `sale.barista_order` (Task 1), `/barista` (Task 3), `Stores.any_coffee?/0`.

- [ ] **Step 1: Failing tests**
  - "Antrean 1" on the printed receipt, in the sale detail and in the popup after paying; a goods-only, a retail and an older sale (no row) have no "Antrean".
  - the menu has "Layar barista" → `/barista` for a coffee store's cashier and for an admin of an organization with a coffee store; not for a retail store's cashier, a retail organization's admin or the superadmin.
  - a coffee cashier's Home has the shortcut "Layar barista" after "Pesanan meja (N)"; a retail cashier's Home is unchanged.
- [ ] **Step 2: Run** — Expected: FAIL. **Step 3: Implement**, the number large on the receipt, above "Meja N · Nama". **Step 4: Run** with `receipt_controller_test.exs`, `receipt_options_test.exs`, `home_live_test.exs` — Expected: PASS.
- [ ] **Step 5: Docs** — CLAUDE.md (tables, `barista.ex`, the retry in `create_sale/3`, "Next stage" removed), IA.md (sitemap, access table, page), spec status.
- [ ] **Step 6: Commit** `feat(layar-barista): the queue number on receipts, and the way in`.

## Final checks

- `mix format --check-formatted`, `mix compile --warnings-as-errors`, `mix credo --all` — Expected: clean.
- The full suite — Expected: 0 failures. `barista_concurrency_test.exs` commits for real: run it alone, with `services_central_concurrency_test.exs`.
- The screen, a receipt and the popup with sample data, at 375, 800 and 1280 px.
- One fresh review of the whole branch.
- The migration on the dev database once the suite is green. Merge and push only when asked.
