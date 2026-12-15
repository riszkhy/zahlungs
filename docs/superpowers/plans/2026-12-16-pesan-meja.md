# Pesan dari meja (QR) Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A coffee-shop customer scans their table's QR, orders menu items under their name, and the cashier takes the order into the cart, is paid, and the sale names the table.

**Architecture:** Two new contexts: `Zahlungs.Tables` (per-store tables, count, tokens) and `Zahlungs.TableOrders` (public orders: place, take, release, reject, pay, cancel). The customer page is a plain controller (`GET/POST /m/:token`, no login, no LiveView) so the caller's address comes from `ZahlungsWeb.ClientIp`. A taken order is paid through `Sales.create_sale/3` with `table_order_id`, which marks it paid inside the sale's transaction. QR images are SVG from `eqrcode`.

**Tech Stack:** Phoenix 1.8 / LiveView 1.2, Ecto + MySQL, `eqrcode` (new dependency, approved).

**Spec:** `docs/superpowers/specs/2026-12-16-pesan-meja-design.md`

## Global Constraints

- Only stores whose `Stores.business_type/1` is `"coffee"` have tables and accept orders.
- Only active `kind: "menu"` products of the table's organization can be ordered.
- Never take a store id, table id, price or shift from the customer; the token decides the table, the table the store.
- Token: `:crypto.strong_rand_bytes(16) |> Base.url_encode64(padding: false)` (22 chars); URL `/m/<token>`.
- `table_count` 0-200. Name 1-40 chars after trim. 1-20 per item, at most 20 lines per order, at most 5 `new` orders per table, at most 10 orders per address per 10 minutes.
- Statuses: `new`, `taken`, `paid`, `rejected`, `cancelled`.
- Copy (verbatim): "Kedai sedang tutup", "QR ini tidak berlaku", "Pesanan terkirim. Silakan bayar di kasir: sebut nama <Nama>, meja <N>.", "Kosongkan atau tunda keranjang dulu.", cancel reason "kasir tutup".
- Admin actions check the role in the database (as `TransferAccounts` does with `as_admin`).
- Tests use made-up values only (the dev DB holds real data). UI text Indonesian, code/comments English. MD3 components for new screens.

## Review Focus

- A token of organization A must never show or order organization B's products: test `place/4` with another organization's product id.
- Two cashiers press Ambil on the same order: only one gets it (`:not_available` for the other).
- A taken order whose cart is paid by a *different* cashier, or paid twice: `create_sale` refuses (`:table_order_unavailable`) and no sale is written.
- Closing one of two open shifts must not cancel `new` orders; closing the last one must.
- Lowering `table_count` and raising it again brings back the same tokens (printed QR keeps working).

---

### Task 1: Tables (dependency, migration, schema, context)

**Files:**
- Modify: `mix.exs` (add `{:eqrcode, "~> 0.2"}`), `mix.lock`
- Create: `priv/repo/migrations/20261216120000_create_dining_tables_and_table_orders.exs`
- Create: `lib/zahlungs/tables.ex`, `lib/zahlungs/tables/table.ex`
- Modify: `lib/zahlungs/stores/store.ex` (field `table_count`, not cast by `changeset/2`)
- Test: `test/zahlungs/tables_test.exs`, fixture `StoresFixtures.coffee_store_fixture/1`, `tables_fixture/1`

**Interfaces:**
- Produces: `Tables.set_count(%User{} = admin, %Store{} = store, n) :: {:ok, Store.t} | {:error, :not_admin | :not_coffee | :invalid_count}`; `Tables.list(store) :: [Table.t]` (active, by number); `Tables.get_by_token(token) :: {:ok, %{table: Table.t, store: Store.t}} | {:error, :invalid}` (crosses organizations: `skip_org_id: true` on the store read; refuses inactive table, inactive store, non-coffee store); `Tables.regenerate(admin, %Table{}) :: {:ok, Table.t} | {:error, :not_admin}`; `Tables.qr_svg(token) :: String.t` (`EQRCode.encode(url) |> EQRCode.svg(width: 240)`, url = `ZahlungsWeb.Endpoint.url() <> "/m/" <> token`).
- Migration also creates `table_orders`, `table_order_items` (Task 3 uses them) and adds `sales.table_number` (int, nil) and `sales.order_name` (string 40, nil), `stores.table_count` (int, default 0, not null).
- `dining_tables`: `store_id` FK delete_all, `number` int, `token` string 32, `active` bool default true, timestamps; unique `[store_id, number]`, unique `token`.
- `table_orders`: `store_id`, `dining_table_id`, `table_number`, `customer_name` 40, `status` string 12, `taken_by_id` (users, nilify), `taken_shift_id` (cashier_shifts, nilify), `sale_id` (sales, nilify), `cancel_reason` string 40, timestamps; index `[store_id, status]`, `[dining_table_id, status]`.
- `table_order_items`: `table_order_id` FK delete_all, `product_id` FK, `name` string, `quantity` int.

- [ ] **Step 1: Add the dependency and fetch it**

Run: `mix deps.get`
Expected: `eqrcode` fetched, compiles.

- [ ] **Step 2: Write the failing tests** in `test/zahlungs/tables_test.exs`:

```elixir
test "set_count creates 1..n with distinct 22-char tokens" # 3 → numbers [1,2,3], each token =~ ~r/^[A-Za-z0-9_-]{22}$/
test "lowering hides the higher numbers, raising brings back the same tokens" # 3 → 1 → 3: list numbers [1] then [1,2,3]; tokens of 2 and 3 equal to the first ones
test "only coffee stores and only admins" # retail store → {:error, :not_coffee}; cashier → {:error, :not_admin}
test "the count must be 0..200" # 201 and -1 → {:error, :invalid_count}
test "get_by_token finds an active table of an active coffee store, from any organization" # also: token of a hidden table → {:error, :invalid}; unknown token → {:error, :invalid}
test "regenerate gives a new token and the old one stops working"
test "qr_svg is an svg naming nothing but the link" # =~ "<svg"
```

- [ ] **Step 3: Run them** — `mix test test/zahlungs/tables_test.exs` → FAIL (module missing).
- [ ] **Step 4: Implement** the migration, `Table` schema, `Tables` context, `Store.table_count`. `set_count` locks the store row, writes `table_count` with `Ecto.Changeset.change/2`, then inserts missing numbers / sets `active` by `number <= n`, in one transaction.
- [ ] **Step 5: Run** → PASS. Commit `feat(pesan-meja): tables per coffee store with QR tokens`.

### Task 2: Admin tables page

**Files:**
- Create: `lib/zahlungs_web/live/table_live/index.ex` (route `/admin/stores/:id/tables`, admin `live_session`)
- Create: `lib/zahlungs_web/controllers/table_print_controller.ex` + `table_print_html/show.html.heex` (route `GET /admin/stores/:id/tables/print`, admin scope, plain printable page)
- Modify: `lib/zahlungs_web/router.ex`, `lib/zahlungs_web/live/store_live/index.ex` (a "Meja" link per coffee store row)
- Test: `test/zahlungs_web/live/table_live_test.exs`, `test/zahlungs_web/controllers/table_print_controller_test.exs`

**Interfaces:**
- Consumes: Task 1.
- Events: `save_count` (`%{"count" => text}`), `regenerate` (`%{"id" => id}`, int or string). Flash "Jumlah meja disimpan." / "QR meja <N> diganti."; errors: "Jumlah meja 0-200." (`:invalid_count`), "Hanya untuk cabang kedai kopi." (`:not_coffee`).
- The store comes from `Stores.get_store!/1` (org guard → 404 for another organization's).

- [ ] **Step 1: Failing tests:** a cashier gets a redirect on both routes (`get/2`); admin `save_count` "4" lists "Meja 1".."Meja 4" and four `<svg`; `regenerate` changes that table's token; a retail store shows "Hanya untuk cabang kedai kopi." and no form; the print page has one `<svg` per active table and the store's name; another organization's store id → 404.
- [ ] **Step 2: Run** → FAIL. **Step 3: Implement** (MD3 components; print page uses the plain layout, 2 columns, each card: store name, "Meja N", QR).
- [ ] **Step 4: Run** → PASS. Commit `feat(pesan-meja): admins set the table count and print the QR codes`.

### Task 3: Placing an order (public page)

**Files:**
- Create: `lib/zahlungs/table_orders.ex`, `lib/zahlungs/table_orders/order.ex`, `lib/zahlungs/table_orders/item.ex`
- Create: `lib/zahlungs_web/order_throttle.ex` (GenServer + ETS like `LoginThrottle`; started in `lib/zahlungs/application.ex`)
- Create: `lib/zahlungs_web/controllers/table_order_controller.ex` + `table_order_html/show.html.heex` + a minimal public layout
- Modify: `lib/zahlungs_web/router.ex` (`scope "/m"`, `pipe_through :browser`: `get "/:token"`, `post "/:token"`)
- Test: `test/zahlungs/table_orders_test.exs`, `test/zahlungs_web/controllers/table_order_controller_test.exs`

**Interfaces:**
- Produces: `TableOrders.menu(store) :: [%{product: Product.t, price: Decimal.t}]` (active menu products, price after today's promotions via `Promotions.active_for(store, LocalTime.today(store))` + `apply/2`); `TableOrders.place(token, name, lines) :: {:ok, Order.t} | {:error, :invalid | :closed | :name_required | :empty | :too_many_lines | :too_many_waiting | :not_on_menu}` where `lines` is `%{product_id => quantity}` (strings or ints; quantity 0 or blank lines are dropped, others must be 1..20 else `:invalid_quantity`); `TableOrders.subscribe(store_id)` → messages `{:table_orders_changed, store_id}`; `OrderThrottle.allow?(ip) :: boolean` (counts the call; 10 per 600 s).
- `:closed` = the store has no open shift. Order items copy the product name.
- Controller: GET shows store name, "Meja N", menu (photo, name, price), name field and a number input per item (`items[<id>]`); closed → "Kedai sedang tutup" without the form; invalid → 404 page "QR ini tidak berlaku". POST: throttle first (refused → "Terlalu banyak pesanan. Coba lagi sebentar lagi."), then `place/3`; success redirects back with flash "Pesanan terkirim. Silakan bayar di kasir: sebut nama <Nama>, meja <N>."; errors re-render with a message and the typed values.

- [ ] **Step 1: Failing context tests:** places an order (status `new`, `table_number`, item names copied, broadcast received after `subscribe`); `:closed` without an open shift; name "  " → `:name_required`, 41 chars → `:name_required`; goods product → `:not_on_menu`; another organization's menu product → `:not_on_menu`; quantity 21 → `:invalid_quantity`; 21 lines → `:too_many_lines`; sixth `new` order on one table → `:too_many_waiting`; hidden table token → `:invalid`; `menu/1` gives a promotion's price.
- [ ] **Step 2: Failing controller tests:** GET valid token shows menu names and "Meja 2"; GET when closed shows "Kedai sedang tutup"; GET unknown → 404 "QR ini tidak berlaku"; POST valid → redirect + flash text; the 11th POST from one address within the window → "Terlalu banyak pesanan" (use `put_req_header`-free distinct `remote_ip` per test via `%{conn | remote_ip: {10, 9, n, 1}}`).
- [ ] **Step 3: Run** → FAIL. **Step 4: Implement.** **Step 5: Run** → PASS. Commit `feat(pesan-meja): customers order from the table's QR`.

### Task 4: Taking, paying, rejecting, closing

**Files:**
- Modify: `lib/zahlungs/table_orders.ex`, `lib/zahlungs/sales.ex`, `lib/zahlungs/sales/sale.ex`, `lib/zahlungs/shifts.ex`
- Test: `test/zahlungs/table_orders_test.exs`, `test/zahlungs/sales_test.exs`, `test/zahlungs/shifts_test.exs`

**Interfaces:**
- Produces: `TableOrders.list_open(user) :: [Order.t]` (store of the user's open shift; `new` ones and those `taken` by this user, oldest first, items preloaded); `TableOrders.take(user, id) :: {:ok, Order.t} | {:error, :no_open_shift | :not_available}` (lock; `new`, or `taken` by this user → `taken` by user + shift); `TableOrders.release(user, id) :: :ok` (`taken` by user → `new`); `TableOrders.reject(user, id) :: :ok | {:error, :not_available}` (`new` only → `rejected`); `TableOrders.lock_for_sale(user, id) :: {:ok, Order.t | nil} | {:error, :table_order_unavailable}` (nil id → `{:ok, nil}`; must be `taken` by this user); each change broadcasts.
- `Sales.create_sale/3` reads `payment[:table_order_id] || payment["table_order_id"]`: a `Multi.run(:table_order, …)` right after `:shift` calls `lock_for_sale/2`; the sale gets `table_number` and `order_name` (= `customer_name`) via `Ecto.Changeset.change/2`; after insert the order becomes `paid` with `sale_id`; broadcast after commit.
- `Shifts.close_shift/3`: inside its transaction, `TableOrders.after_shift_closed(shift)`: orders `taken` by that shift → `new`; then, if the store has no other open shift, its `new` orders → `cancelled`, `cancel_reason: "kasir tutup"`. Broadcast after commit.

- [ ] **Step 1: Failing tests:** two users `take` the same order → second `{:error, :not_available}`; `reject` a taken order → `:not_available`; a sale with `table_order_id` copies `table_number` 3 / `order_name` "Budi" and marks the order `paid` with `sale_id`; paying it again or by another cashier → `{:error, :table_order_unavailable}` and sale count unchanged; closing one of two open shifts in the store keeps `new` orders and frees the closing shift's `taken` one; closing the last one cancels them with "kasir tutup".
- [ ] **Step 2: Run** → FAIL. **Step 3: Implement.** **Step 4: Run** → PASS. Commit `feat(pesan-meja): cashiers take, pay or reject table orders; closing the till cancels the rest`.

### Task 5: Cashier screen and receipts

**Files:**
- Modify: `lib/zahlungs_web/live/cashier_live.ex`, `lib/zahlungs_web/components/core_components.ex` (`sale_receipt`), `lib/zahlungs_web/controllers/receipt_html/show.html.heex`
- Test: `test/zahlungs_web/live/cashier_live_test.exs`, `test/zahlungs_web/controllers/receipt_controller_test.exs`

**Interfaces:**
- Consumes: Task 4.
- Assigns: `table_orders` (list), `table_orders_open` (bool), `table_order` (the order in the cart or nil). Only when the open shift's store is coffee; subscribes to `TableOrders.subscribe/1` when connected; `{:table_orders_changed, _}` reloads and pushes `beep` `%{type: "ok"}` when the count of `new` grew.
- Events: `toggle_table_orders`; `take_table_order` (`%{"id"}`): cart not empty → flash "Kosongkan atau tunda keranjang dulu."; ok → cart filled with the items (current prices; an inactive product is left out with flash "Sebagian item sudah tidak dijual."), sheet closed; `release_table_order` → order back to `new`, cart reset; `reject_table_order` (`%{"id"}`). Removing the last line or `new_sale` while `table_order` is set releases it. `hold` is refused while `table_order` is set ("Kembalikan pesanan meja ke antrean dulu."). `confirm_checkout` sends `table_order_id`; `:table_order_unavailable` → flash "Pesanan meja ini sudah diproses di kasir lain." and cart reset.
- Cart header shows "Meja N · Nama"; sheet rows "Meja 5 · Budi · 3 item · <time ago>" with items and buttons Ambil / Tolak.
- Receipts and sale detail print "Meja N · Nama" when `table_number` is set.

- [ ] **Step 1: Failing tests** (LiveDriver, coffee store): the button shows the count of `new` orders; take fills the cart and shows "Meja 2 · Budi"; take with a non-empty cart → the flash; confirm_checkout makes a sale with `table_number` 2 and the order `paid`; release puts it back to `new`; reject removes it from the list; hold is refused with the flash; a retail store has no button; a receipt of a table sale contains "Meja 2 · Budi".
- [ ] **Step 2: Run** → FAIL. **Step 3: Implement.** **Step 4: Run** → PASS. Commit `feat(pesan-meja): the cashier's table-order queue`.

### Task 6: Docs

- [ ] Update `CLAUDE.md` (tables list: `dining_tables`, `table_orders`, `table_order_items`; a bullet under Multi-store "Table orders" summarizing the contexts, routes and rules), `docs/IA.md` (admin page, public `/m/:token`). Commit `docs(pesan-meja): table orders in CLAUDE.md and IA`.

## Final checks

- `mix test` → 0 failures (stop the dev server first).
- `mix credo` → no issues. `mix format --check-formatted` → OK.
