# Promo beli X gratis Y Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An admin can make a "buy X, get Y free" promotion on products or categories; the cashier screen, the sale and the receipt take off the free ones by themselves.

**Architecture:** `promotions` gets a third `kind`, `buy_get`, with two integer columns. The pure rule moves from `Zahlungs.Promotions` to `Zahlungs.Promotions.Rule`, which now looks at the whole cart: each line's own discount first, then every `buy_get` promotion that takes off more claims the lines it needs. `Sales.create_sale/3` and the cashier screen already call `Promotions.apply/2` with the whole cart, so neither changes how it prices.

**Tech Stack:** Elixir, Ecto on MariaDB, Phoenix LiveView. No new dependency.

**Spec:** `docs/superpowers/specs/2026-12-27-promo-beli-gratis-design.md`

## Global Constraints

- One promotion per line. Consignment products are neither counted nor free.
- Free ones: units from the dearest down, in blocks of X+Y; in each full block the Y cheapest. The rest is paid. A menu item's price includes its options.
- A line with a percent or rupiah discount of its own joins only when that takes off more in total; on a tie it keeps its own.
- The total never depends on the order of the lines: the server sorts them by product, the screen by when they were added.
- `buy_quantity` 1 to 99, `free_quantity` 1 to `buy_quantity`; both null for the other kinds; `value` 0 for `buy_get`.
- The offer reads "Beli X gratis Y", the reminder "Beli X gratis Y: tambah N lagi, gratis".
- `apply/2` keeps its result: every line plus `discount`, `promotion_id`, `promotion_name`, in the order given.
- `Sales.create_sale/3` is not changed.
- Texts in Indonesian, code and commits in English; tests use made-up names. The migration runs on the dev database only after the user's yes.

## Review Focus

1. Goods with nothing left in stock to add: the reminder must not promise a free one the cashier can't add (Task 3).
2. The same cart with its lines in another order, as the server sorts them: the sale isn't refused as "Harga atau promo berubah" (Task 2).
3. The QR page, which prices the whole menu in one call: no menu item becomes free (Task 2).
4. The promotion ends while the cart is on screen: the sale is refused, the screen shows the new total (Task 3).
5. The admin changes the kind on a form that is half filled in: nothing typed is lost, and a hidden field doesn't stop the save (Task 4).

---

### Task 1: The new kind

**Files:**
- Create: `priv/repo/migrations/20261227130000_add_buy_get_to_promotions.exs`
- Modify: `lib/zahlungs/promotions/promotion.ex`, `test/support/fixtures/promotions_fixtures.ex`
- Test: `test/zahlungs/promotions_test.exs`

**Interfaces:**
- Produces:
  - `%Promotion{kind: "buy_get", buy_quantity: integer, free_quantity: integer, value: 0}`.
  - `Promotion.offer(%Promotion{kind: "buy_get"}) :: String.t()` → `"Beli 2 gratis 1"`.
  - `buy_get_fixture(buy, free, attrs)` in `PromotionsFixtures`: `promotion_fixture/1` with this kind.

- [ ] **Step 1: Failing tests** in `describe "promotions"`
  - created with `"kind" => "buy_get", "buy_quantity" => "2", "free_quantity" => "1"` and no `value` → 2, 1, value 0; with a leftover `"value" => "abc"` too.
  - refused, with an error on the field named: buy `""`, `"0"`, `"100"`, `"1.5"` (`buy_quantity`); free `""`, `"0"`, and 3 with buy 2 (`free_quantity`).
  - buy 1 free 1 and buy 99 free 99 are accepted.
  - changed to `percent` with value 10 → both quantities nil; a `percent` one created with `buy_quantity` 2 → nil.
  - `set_active/3` off and on again keeps 2 and 1.
  - `Promotion.offer/1` → `"Beli 2 gratis 1"`.
- [ ] **Step 2: Run** `mix test test/zahlungs/promotions_test.exs` — Expected: the new ones FAIL (`kind` is invalid).
- [ ] **Step 3: Migration.** `up`: two nullable integer columns. `down`: `UPDATE promotions SET active = 0, kind = 'amount' WHERE kind = 'buy_get'`, then the columns go; a comment says why (the version before doesn't know the kind and its cashier screen would crash).
- [ ] **Step 4: Changeset.** For `buy_get`, `value` isn't cast and is put to 0; for the others the quantities are put to nil and `value` is validated as now. The message for free > buy: "tidak boleh lebih banyak dari jumlah beli".
- [ ] **Step 5: Run** the file — Expected: PASS. On the test database: `mix ecto.rollback --step 1`, then `mix ecto.migrate` (`MIX_ENV=test`, nobody else using it) — Expected: both succeed.
- [ ] **Step 6: Commit** `feat(promo-beli-gratis): a promotion can be buy X get Y`.

### Task 2: The rule

**Files:**
- Create: `lib/zahlungs/promotions/rule.ex`, `test/zahlungs/promotions/rule_test.exs`
- Modify: `lib/zahlungs/promotions.ex` (`apply/2` and `discount_for/3` delegate), `lib/zahlungs/table_orders.ex` (`menu/1`)
- Test: also `test/zahlungs/promotions_test.exs`, `test/zahlungs/sales_options_test.exs`, `test/zahlungs/table_orders_test.exs`

**Interfaces:**
- Consumes: Task 1.
- Produces: `Rule.apply(lines, promotions)` = `Promotions.apply/2`; `Rule.matches?(promotion, product)`; `Rule.discount_for(promotion, unit_price, quantity)` (percent and amount only).

The algorithm, which was tried on 100,000 random carts before the spec was agreed:

1. `own` = each line's best percent or amount promotion, as today.
2. For one `buy_get` promotion and the lines that match it and aren't claimed: sort by price down, then own discount up, product id up, quantity down, place in the cart. Lay their units out in that order; unit `n` (from 0) is free when it is in a full block and `rem(n, x + y) >= x`. Free units before unit `n`: `div(n, x + y) * y + max(rem(n, x + y) - x, 0)`, so a line's are a difference of two of these; no list of units is needed.
3. Which lines join: start with all of them; while leaving out a line that has an own discount loses nothing (free value without it + its own discount ≥ free value with it), leave out the one that gains most. Compare with only the lines without an own discount, and take the better.
4. Gain = the free value − the own discounts of the claimed lines (those with a unit in a full block). The promotion with the largest gain above 0 (tie: smaller id) claims its lines; repeat with the lines and promotions left.
5. A claimed line gets free units × price and the promotion's id and name, also when that is 0. The others keep `own`.

- [ ] **Step 1: Failing tests** in `rule_test.exs` (structs, no database), as `{prices and quantities} → discounts per line`, buy 2 get 1 unless said:
  - the spec's table: `2×20000 → 0`; `3×20000 → 20000`; `25000, 20000, 5000 → 0, 0, 5000`; `3×20000, 1×5000 → 20000, 0`; `3×20000, 3×5000 → 20000, 5000`.
  - one product in two lines, `2×20000` and `1×20000`: the second is free, also with the lines swapped; both lines carry the promotion's id and name.
  - buy 1 get 1: `4×10000 → 20000`. Buy 3 get 2: `5×10000 → 20000`, `4×10000 → 0`.
  - by category, two products of it count together; another category's doesn't.
  - consignment: `2×20000` and a consigned `1×20000` → 0, no promotion on it.
  - with 10% on the product (20000): 2 → 4000 and the percent promotion's name; 3 → 20000 and the other's; 4 in one line → 20000.
  - a product with 10% (25000) beside 3 × 20000 without: `2500` of its own and `20000`.
  - 1 × 10000 with 100% off beside 2 × 10000: 10000 in all, from the line's own promotion (a tie).
  - two `buy_get` promotions on the same product: the larger discount wins; equal → the smaller id.
  - the lines come back in the order given, with their other keys.
  - random carts, `:rand.seed(:exsss, {1, 2, 3})`, 500 of each: with one `buy_get` promotion and nothing else, one more unit never raises the total by more than its price; with a `buy_get` and percent promotions, shuffling the lines leaves the total as it is, the discounts are never less in all than the lines' own, and none is above its line.
- [ ] **Step 2: Run** `mix test test/zahlungs/promotions/rule_test.exs` — Expected: FAIL, `Rule` undefined.
- [ ] **Step 3: Implement** `Rule`; `Promotions` delegates and its moduledoc names the new kind. Run it with `promotions_test.exs` — Expected: PASS, the old tests unchanged.
- [ ] **Step 4: Failing test** in `table_orders_test.exs`: two menu items in one buy 1 get 1 promotion → `menu/1` gives both their full price. **Run** — Expected: FAIL (one is free). Price each item on its own in `menu/1`. **Run** — Expected: PASS.
- [ ] **Step 5: Tests of the sale** (they should pass at once; if not, the rule is wrong, not the sale)
  - `promotions_test.exs`: two products of one category, added dear after cheap, with the `expected_total` the screen's order gives → sold; discount on the right `sale_item`, `line_total` net, `subtotal` and `total` right, stock less for all three units; `Promotions.report/3` → `items` 3 and `revenue` what was paid; `return_sale/2` → stock back for all three.
  - `sales_options_test.exs`: two items with and one without an option: the cheapest is free, with its option's price when it has one.
- [ ] **Step 6: Run** the four files and `shift_report_test.exs` — Expected: PASS.
- [ ] **Step 7: Commit** `feat(promo-beli-gratis): the cart's cheapest are free, per full set`.

### Task 3: Cashier screen and receipts

**Files:**
- Modify: `lib/zahlungs/promotions/rule.ex`, `lib/zahlungs/promotions.ex`, `lib/zahlungs_web/live/cashier_live.ex`, `lib/zahlungs_web/components/core_components.ex`, `lib/zahlungs_web/controllers/receipt_html/show.html.heex`
- Test: `test/zahlungs/promotions/rule_test.exs`, `test/zahlungs_web/live/cashier_live_test.exs`, `test/zahlungs_web/live/cashier_options_test.exs`, `test/zahlungs_web/controllers/receipt_controller_test.exs`

**Interfaces:**
- Consumes: Tasks 1 and 2.
- Produces:
  - `Promotions.reminders(lines, promotions) :: [%{promotion_id, offer: String.t(), add: pos_integer}]`, by promotion id. A line may have `:stock`; without it there is room.
  - `CoreComponents.promoted?(line_or_item) :: boolean`: it has a promotion's name and a discount above 0.

A reminder: the matching units' `r = rem(units, x + y)` is at least X, and for some matching line with room for `add = x + y - r` more units, the cart with those units added costs no more than now.

- [ ] **Step 1: Failing tests, reminders** (`rule_test.exs`), buy 2 get 1: 2 units → `add: 1`, offer `"Beli 2 gratis 1"`; 0, 1, 3, 4 → none; 5 → `add: 1`; buy 3 get 2 with 3 → `add: 2`, with 4 → `add: 1`; 2 different products of the category → one reminder; 2 units with 60% off of their own → none; stock 2 of 2 → none; stock 2 of 2 on the cheapest, room only on a dearer one → none; consigned only → none.
- [ ] **Step 2: Failing tests, screen**
  - `cashier_live_test.exs`: 2 units → "Beli 2 gratis 1: tambah 1 lagi, gratis" and no "Hemat promo"; the third → the sentence goes, "Hemat promo", total of two; `dec` → back. Two products of one category, the dearer added last: `priced_cart` total = `last_sale.total` after `checkout/1`, no error. The promotion turned off while the cart is open → "Harga atau promo berubah" and the total of three.
  - a paid line of the set shows no promotion name in the cart, the popup or the receipt after paying; `refute html =~ "−Rp 0"`.
  - `cashier_options_test.exs`: two of one choice and one of another → the reminder at 2, one free at 3; a table order of three taken into the cart → one free.
  - `receipt_controller_test.exs`: a sale with a paid and a free line → the name once, "Hemat promo", no `-Rp 0`.
- [ ] **Step 3: Run** the four files — Expected: the new ones FAIL.
- [ ] **Step 4: Implement.** `reminders/2` in `Rule`. `assign_totals/1` assigns `promo_reminders` from the same lines it prices; one `<p>` per reminder under the cart's table, `role="status"`, in the tone of the promotion's line. `promoted?/1` decides every place that shows a line's promotion (cart twice, popup, `core_components` receipt, printed receipt).
- [ ] **Step 5: Run** the four files — Expected: PASS.
- [ ] **Step 6: Commit** `feat(promo-beli-gratis): the cashier sees what is free and what is missing`.

### Task 4: The admin's form, the QR page, the docs

**Files:**
- Modify: `lib/zahlungs_web/live/promotion_live/index.ex`, `lib/zahlungs/promotions.ex`, `lib/zahlungs/table_orders.ex`, `lib/zahlungs_web/controllers/table_order_html.ex`, `CLAUDE.md`, `docs/IA.md`, `docs/DEPLOYMENT.md`
- Test: `test/zahlungs_web/live/promotion_live_test.exs`, `test/zahlungs/table_orders_test.exs`, `test/zahlungs_web/controllers/table_order_controller_test.exs`

**Interfaces:**
- Consumes: Tasks 1 and 2.
- Produces: `Promotions.offers(product, promotions) :: [String.t()]` (each text once); `TableOrders.menu/1`'s rows gain `offers`.

- [ ] **Step 1: Failing tests, form**
  - a new form has `promotion[value]` and neither `promotion[buy_quantity]` nor `promotion[free_quantity]`; the event `"change"` with `kind: "buy_get"` turns that round, with 2 and 1 filled in.
  - `"change"` keeps what was typed: name, dates, a rupiah value "1.500" (still "1.500" after switching to `buy_get` and back), a ticked category and store, "Aktif" unticked.
  - saved as buy 3 get 1 with a product → stored so; the list shows "Beli 3 gratis 1"; its edit form shows 3 and 1.
  - free 2, buy 1 → stays on the form with "tidak boleh lebih banyak dari jumlah beli".
  - an unclear rupiah value is still refused; a percent promotion edited and saved is as before.
- [ ] **Step 2: Failing tests, QR page:** `menu/1` → `offers: ["Beli 2 gratis 1"]` for an item in it, `[]` for others and for one in a percent promotion; `GET /m/:token` shows the text once, by that item, and its full price.
- [ ] **Step 3: Run** the three files — Expected: the new ones FAIL.
- [ ] **Step 4: Implement.** The form's `phx-change="change"` puts the form again from the params without an action (no errors while typing) and keeps the raw text of `value` in an assign the field shows, because casting "1.500" would read 1.5. `read_value/1` doesn't look at `value` for `buy_get`. Kind option: `{"Beli X gratis Y", "buy_get"}`; fields "Beli" and "Gratis", type number, min 1, max 99. The page's subtitle and moduledoc name the new kind.
- [ ] **Step 5: Run** the three files — Expected: PASS.
- [ ] **Step 6: Docs.** `CLAUDE.md`: the promotions bullet (kind, `Rule`, blocks, reminders, `menu/1` prices one by one); "Next sub-projects" loses this one. `docs/IA.md`: Promo and Keranjang. `docs/DEPLOYMENT.md`, upgrade notes: migration `20261227130000`, safe before the restart; to go back, roll it back with the new version first, which turns these promotions off.
- [ ] **Step 7: Commit** `feat(promo-beli-gratis): admins set it, the QR page tells it`.

---

## Final checks

- [ ] `mix format --check-formatted`, `mix credo` on the changed files, `MIX_ENV=test mix compile --warnings-as-errors` — Expected: clean.
- [ ] The whole suite — Expected: 0 failures.
- [ ] With the user's yes: the migration on the dev database. Then in the browser, saving nothing: the form at `/admin/promotions/new` (switching kinds keeps what was typed; phone width).
