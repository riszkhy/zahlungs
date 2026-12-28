# Promo minimal belanja Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An admin can make a "spend Rp 100.000, get Rp 10.000 off" promotion; the cashier screen, the sale, the receipt and the reports take it off by themselves.

**Architecture:** `promotions` gets two kinds, `spend_amount` and `spend_percent`, without targets. A new pure module, `Zahlungs.Promotions.Spend`, takes the lines `Promotions.apply/2` has priced and gives the note's discount with each line's share of it. The cashier screen and `Sales.create_sale/3` both call it. A line's `line_total` is stored net of its share, so reports that read it need no change; what shows a note adds the share back.

**Tech Stack:** Elixir, Ecto on MariaDB, Phoenix LiveView. No new dependency.

**Spec:** `docs/superpowers/specs/2026-12-28-promo-minimal-belanja-design.md`

## Global Constraints

- The spend = the lines after product promotions, before the manual discount and tax, without consignment lines. Consignment lines never get a share.
- One spend promotion per note: threshold reached and the largest discount; on a tie the smaller id. No multiples. It combines with product promotions.
- `spend_percent` is floored to the rupiah, then capped at `max_discount` when set.
- `line_total = unit_price × quantity − discount − spend_discount`; `sales.subtotal` = sum of `line_total`; `total = subtotal − discount + tax`; `sales.spend_discount` = sum of the items'.
- The manual discount is at most the subtotal after all promotions, and a cashier's percent limit is of that.
- The total never depends on the order of the lines.
- `min_spend` whole rupiah, 1 to 1.000.000.000; the rupiah discount whole, 1 to below `min_spend`; percent above 0 to 100; `max_discount` whole and above 0, or empty.
- Texts: "Belanja Rp 100.000 potong Rp 10.000", "Belanja Rp 100.000 potong 10% (maks. Rp 20.000)", reminder "<that>: kurang Rp 8.000 lagi", with " (barang titipan tidak dihitung)" when the cart has consignment goods.
- `Promotions.apply/2` keeps its result and ignores the new kinds.
- Texts in Indonesian, code and commits in English; tests use made-up names. **The dev database is the production database:** the migration runs there only after the user's yes that names production. Until then only the test database.

## Review Focus

1. A cart whose goods are all free after product promotions: a spend of 0, no division by zero (Task 2).
2. The promotion ends, or another starts, while the cart is on screen: the sale is refused and the screen shows the new total (Task 4).
3. A manual discount that was allowed until the spend discount came in: the screen says why Bayar is off, instead of the sale being refused (Task 4).
4. A saved product promotion changed to minimum spend: its products and categories are gone from the database, or an app of the version before would still take it off per product (Task 1).
5. The screen's lines in another order than the server's, with a share that doesn't divide evenly: not refused as "Harga atau promo berubah" (Task 3).

---

### Task 1: The new kinds

**Files:**
- Create: `priv/repo/migrations/20261228120000_add_spend_promotions.exs`, `lib/zahlungs/rupiah.ex`
- Modify: `lib/zahlungs/promotions/promotion.ex`, `lib/zahlungs/sales/sale.ex`, `lib/zahlungs/sales/sale_item.ex`, `lib/zahlungs/deposits.ex`, `test/support/fixtures/promotions_fixtures.ex`
- Test: `test/zahlungs/promotions_test.exs`

**Interfaces:**
- Produces:
  - `%Promotion{kind: "spend_amount" | "spend_percent", value, min_spend, max_discount}`; `Promotion.spend?(promotion_or_kind) :: boolean`.
  - `Promotion.offer/1` also for these kinds (texts above; a percent without trailing zeros and with a comma: `2,5%`).
  - `Zahlungs.Rupiah.format(Decimal.t()) :: String.t()` → `"Rp 100.000"`, moved out of `Deposits`' private `rupiah/1`, which now calls it.
  - `%Sale{spend_discount, promotion_id, promotion_name}`, `%SaleItem{spend_discount}`. `SaleItem.changeset/2` casts its new field; `Sale.changeset/2` does not cast the three (they are put, like `transfer_to`).
  - `spend_fixture(min_spend, off, attrs \\ %{})` in `PromotionsFixtures`: `off` is `"10000"` or `"10%"`; without targets.

- [ ] **Step 1: Failing tests** in `describe "promotions"`
  - `spend_amount` with `"min_spend" => "100000", "value" => "10000"` and no products → saved, no targets, `max_discount` nil. The same with leftover `product_ids`, `buy_quantity` → none of them kept.
  - `spend_percent` with value `"10"`, `max_discount` `"20000"` → kept; with `""` → nil.
  - refused, with the error on the field named: `min_spend` `""`, `"0"`, `"-1"`, `"1000000001"`, `"100000.50"`; `value` `"0"`, `"100000"` and `"150000"` for `spend_amount` with 100.000 ("harus lebih kecil dari minimal belanja"), `"10000.50"`; `value` `"0"` and `"101"` for `spend_percent`; `max_discount` `"0"`, `"-1"`, `"0.50"`.
  - a saved product promotion updated to `spend_amount` → `promotion_targets` has no row of it (Review Focus 4); back to `percent` without products → error on `product_ids`; with one → `min_spend` and `max_discount` nil.
  - `spend_amount` 10.000 changed to `spend_percent` without a new value → refused (10.000 isn't a percentage).
  - `offer/1`: the two texts, and `"Belanja Rp 100.000 potong 2,5%"` without a cap.
- [ ] **Step 2: Run** `mix test test/zahlungs/promotions_test.exs` — Expected: the new ones FAIL (`kind` is invalid).
- [ ] **Step 3: Migration.** `up`: `promotions` + `min_spend`, `max_discount` (decimal 12,2, null); `sales` + `spend_discount` (decimal 12,2, not null, default 0), `promotion_id` (references promotions, `on_delete: :nilify_all`), `promotion_name` (string 80), index on `promotion_id`; `sale_items` + `spend_discount` like the sale's. `down`: first `UPDATE promotions SET active = 0, kind = 'amount' WHERE kind IN ('spend_amount', 'spend_percent')`, then the columns go (the foreign key with them).
- [ ] **Step 4: Implement.** The changeset's terms per kind: `cast_terms/2` gets a clause for the spend kinds that empties `product_ids` and `category_ids` and casts `value`, `min_spend`, `max_discount` (the last only for percent); the other kinds put both new fields to nil. `validate_targets/1` is skipped for the spend kinds. Messages: "harus rupiah penuh", "harus 1 sampai 1.000.000.000", "harus lebih kecil dari minimal belanja".
- [ ] **Step 5: Run** `mix test test/zahlungs/promotions_test.exs test/zahlungs/deposits_test.exs` — Expected: PASS. On the test database, nobody else using it: `MIX_ENV=test mix ecto.rollback --step 1`, then `MIX_ENV=test mix ecto.migrate` — Expected: both succeed.
- [ ] **Step 6: Commit** `feat(promo-minimal-belanja): a promotion can ask for a minimum spend`.

### Task 2: The rule

**Files:**
- Create: `lib/zahlungs/promotions/spend.ex`, `test/zahlungs/promotions/spend_test.exs`
- Modify: `lib/zahlungs/promotions.ex` (two delegates), `lib/zahlungs/promotions/rule.ex`
- Test: also `test/zahlungs/promotions/rule_test.exs`

**Interfaces:**
- Consumes: lines as `Promotions.apply/2` returns them (`product.consignment`, `quantity`, `unit_price`, `discount`); `Promotion.spend?/1`, `Promotion.offer/1`.
- Produces (pure, no database; `Promotions.spend/2` and `Promotions.spend_reminder/2` delegate):
  - `Spend.spend(lines, promotions) :: {lines, %{spend_discount: Decimal, promotion_id: id | nil, promotion_name: String | nil}}`: every line in its place with a `spend_discount`; the map is what a sale stores (0, nil, nil without one).
  - `Spend.spend_reminder(lines, promotions) :: %{promotion_id, offer: String, missing: Decimal, consignment?: boolean} | nil`.

**Algorithm.** In whole cents, like `Rule`.
- Discount of promotion `p` at a spend `s`: nothing below `min_spend`; else the value, or `floor` to the rupiah of the percent, capped at `max_discount`; never above `s`. The best: largest, then smallest id.
- Shares: the unit is a rupiah when the discount and every counted line are whole rupiah, else a cent. Each counted line gets `div(net × discount, spend)` units; the units left over go one each to the largest remainders (then the larger net, then the place). That is exact and never above a line's net.
- Reminder: for each distinct `min_spend` above the spend, lowest first: the best promotion at that very spend, when it has that `min_spend` and takes off more there than those already reached would. The first one found; nil unless the spend is at least half of it.

- [ ] **Step 1: Failing tests** in `spend_test.exs` (async, helpers like `rule_test.exs`)
  - both example tables of the spec, through `Rule.apply/2` first: 99.000 → 0; 100.000 → 10.000; 250.000 → 10.000; 120.000 with 10% off → 10.000 at 108.000; 90.000 + consignment 30.000 → 0; 110.000 + 30.000 → 10.000 and the consignment line's share 0; percent 150.000 → 15.000, 300.000 → 20.000; 100.005 × 10% → 10.000.
  - 104.000 with 5.000 off → 0, reminder missing 1.000.
  - shares of 80.000 and 28.000 for 10.000 → 7.407 and 2.593.
  - two tiers (100.000/10.000, 200.000/25.000): 150.000 → 10.000, 200.000 → 25.000; equal discounts → the smaller id.
  - with buy 2 get 1 filled: the free unit isn't in the spend.
  - an empty cart; all goods consignment; all goods free (100% off) with a promotion running → 0, nil, no crash (Review Focus 1).
  - 500 random carts with a fixed seed (`rule_test.exs`'s way): shares sum to the discount; each between 0 and the line's net; 0 on consignment; the total is the same for the shuffled cart.
  - reminder: 49.999 → nil, 50.000 → missing 50.000, 92.000 → missing 8.000, 100.000 → nil; tiers at 150.000 → the 200.000 one; a higher tier that takes off no more → nil; `consignment?` true with such goods; over random carts: with exactly `missing` more the discount is that promotion's and larger than now.
  - in `rule_test.exs`: `apply/2` and `reminders/2` with a spend promotion in the list give what they give without it.
- [ ] **Step 2: Run** `mix test test/zahlungs/promotions` — Expected: FAIL (`Spend` is undefined).
- [ ] **Step 3: Implement** `Spend`; in `Rule` a line's own discounts are chosen from the `percent` and `amount` promotions only.
- [ ] **Step 4: Run** the same — Expected: PASS.
- [ ] **Step 5: Commit** `feat(promo-minimal-belanja): the rule for a minimum spend`.

### Task 3: The sale and the reports

**Files:**
- Modify: `lib/zahlungs/sales.ex` (`price_items/2`, `do_create_sale/3`, `insert_items_and_decrement_stock/2`, `sales_report/3`), `lib/zahlungs/shifts.ex` (`shift_report/1`), `lib/zahlungs/promotions.ex` (`report/3`)
- Test: `test/zahlungs/promotions_test.exs`, `test/zahlungs/shift_report_test.exs`, `test/zahlungs/daily_report_test.exs`

**Interfaces:**
- Consumes: `Promotions.spend/2`, `spend_fixture/3`.
- Produces: `create_sale/3` stores the spend discount; the checks after it (`expected_total`, the manual discount, the cashier's limit, the credit limit) see the net lines. `sales_report/3` and `shift_report/1` keep their keys, `promo_discount` having both kinds. `Promotions.report/3` keeps its row shape; a spend promotion's row counts the non-consignment items of its notes.

- [ ] **Step 1: Failing tests** in `promotions_test.exs`, `describe "minimum spend"`
  - goods of 80.000 (4 × 20.000) and 28.000 (2 × 14.000) with 100.000/10.000: `spend_discount` 10.000, `promotion_id` and `promotion_name` on the sale, subtotal and total 98.000; the items' shares 7.407 and 2.593, `line_total` 72.593 and 25.407, their own `discount` 0 and `promotion_id` nil.
  - sold with the lines in the other order and `expected_total` 98.000 → recorded; with 108.000 → `{:error, :prices_changed}` (Review Focus 5).
  - below the threshold: 0, nil, nil. A promotion of another store, ended, or off: the same.
  - limit 10%: a cashier's discount of 9.800 is accepted, 9.801 → `:discount_over_limit`; 98.001 → `:invalid_discount` for an admin.
  - on credit: the customer owes 98.000.
  - reports: `gross_sales` 98.000, `promo_discount` 10.000, `gross_profit` = 98.000 − cost; `top_products` and `sales_by_category` give 72.593 and 25.407; `Promotions.report/3` one row: 6 items, 10.000, 98.000. With a product promotion too: two rows, the largest discount first.
  - with a consignment item in the note: its `line_total` whole, `consignment_settlement/3` unchanged, not counted in the promotion's row.
  - returned: out of every report, stock back.
  - in `shift_report_test.exs`: `promo_discount` has both; `gross − promo_discount − manual_discount + tax == net`; the same sum over two shifts in `daily_report_test.exs`.
- [ ] **Step 2: Run** the three files — Expected: the new ones FAIL.
- [ ] **Step 3: Implement.** The shift's store and today decide the promotions once for both rules. The three fields go on the sale with `Ecto.Changeset.change/2`.
- [ ] **Step 4: Run** the three files and `test/zahlungs/sales_test.exs test/zahlungs/sales_options_test.exs test/zahlungs/customers_test.exs` — Expected: PASS.
- [ ] **Step 5: Commit** `feat(promo-minimal-belanja): the sale takes it off, the reports show it`.

### Task 4: Cashier screen and receipts

**Files:**
- Modify: `lib/zahlungs_web/live/cashier_live.ex` (`assign_totals/1`, `amount_error`, the cart, the popup), `lib/zahlungs_web/components/core_components.ex` (sale detail), `lib/zahlungs_web/controllers/receipt_html/show.html.heex`
- Test: `test/zahlungs_web/live/cashier_live_test.exs`, `test/zahlungs_web/controllers/receipt_controller_test.exs`, `test/zahlungs_web/live/sales_live_test.exs`

**Interfaces:**
- Consumes: `Promotions.spend/2`, `Promotions.spend_reminder/2`; the sale's and items' `spend_discount`.
- Produces: `CoreComponents.before_spend(sale_or_item) :: Decimal` = `subtotal` or `line_total` + `spend_discount`.

- [ ] **Step 1: Failing tests**
  - Cashier, 100.000/10.000: 92.000 of goods shows "Belanja Rp 100.000 potong Rp 10.000: kurang Rp 8.000 lagi" and no discount; one more item to 108.000 → "Subtotal" 108.000, the promotion's name with −10.000, Total 98.000, no reminder; the popup the same; confirming records 98.000.
  - with consignment goods in the cart the reminder ends in "(barang titipan tidak dihitung)".
  - the promotion turned off meanwhile → "Harga atau promo berubah", then Total 108.000 (Review Focus 2).
  - limit 10%, manual discount 9.900 on 99.000 (allowed), then goods to 108.000 → "Diskon maksimal 10% dari subtotal setelah promo." and Bayar off (Review Focus 3). Without a spend discount the text stays "dari subtotal.".
  - the price in the option popup isn't cut by a spend promotion.
  - Receipt and sale detail: item lines 80.000 and 28.000, Subtotal 108.000, the promotion's name once with 10.000, Total 98.000; no such row for a sale without one.
- [ ] **Step 2: Run** the three files — Expected: the new ones FAIL.
- [ ] **Step 3: Implement.** `@subtotal` stays what is shown (before the spend discount); a new assign `spend` holds the map of `Promotions.spend/2`; total, change, limits and credit go by the net. The order everywhere: Hemat promo, Subtotal, the promotion's row, Diskon, Pajak, Total.
- [ ] **Step 4: Run** the three files and `test/zahlungs_web/live/cashier_options_test.exs` — Expected: PASS.
- [ ] **Step 5: Commit** `feat(promo-minimal-belanja): the cashier screen, the receipt and the sale detail`.

### Task 5: The admin's form, the QR page, the docs

**Files:**
- Modify: `lib/zahlungs_web/live/promotion_live/index.ex`, `lib/zahlungs/table_orders.ex`, `lib/zahlungs_web/controllers/table_order_controller.ex`, `lib/zahlungs_web/controllers/table_order_html/show.html.heex`, `CLAUDE.md`, `docs/IA.md`, `docs/DEPLOYMENT.md`
- Test: `test/zahlungs_web/live/promotion_live_test.exs`, `test/zahlungs_web/controllers/table_order_controller_test.exs`

**Interfaces:**
- Produces: `TableOrders.spend_offers(store) :: [String.t()]`, the offers of today's spend promotions, lowest `min_spend` first, each text once.

- [ ] **Step 1: Failing tests**
  - the kinds "Minimal belanja, potong Rp" and "Minimal belanja, potong %" show "Minimal belanja"; only the percent one "Maksimal potongan (boleh kosong)"; both hide the product search and the categories.
  - switching percent → minimum spend → percent loses nothing: value, picked products, ticked categories, `min_spend`.
  - saved with "100.000" and "10.000" → listed as "Belanja Rp 100.000 potong Rp 10.000", target "Semua barang"; opened again it shows "100.000" and "10.000"; a percent one shows "2,5" and "20.000".
  - "100,000.00" in either field → refused, naming the field ("Minimal belanja: tulis seperti 1.500.000."); the discount above the minimum spend stays on the form with its message.
  - after a lost connection (`recover`) the new fields are there again.
  - QR page: the offer once above the menu, menu prices uncut; nothing without such a promotion or when it is for another store.
- [ ] **Step 2: Run** both files — Expected: the new ones FAIL.
- [ ] **Step 3: Implement.** The hidden parts stay in the page (`hidden`), so a switch back finds them. The page's subtitle becomes "Potongan atau barang gratis otomatis (khusus admin)".
- [ ] **Step 4: Run** both files — Expected: PASS.
- [ ] **Step 5: Docs.** `CLAUDE.md`: the `promotions.ex` point, and the money rule under "Sale items are snapshots"; `docs/IA.md`: the cashier's cart, the Promo section; `docs/DEPLOYMENT.md`: the migration before the restart, no such promotion before the new version runs, `Release.rollback(Zahlungs.Repo, 20261228120000)` to go back.
- [ ] **Step 6: Commit** `feat(promo-minimal-belanja): the admin's form, the QR page and the docs`.

---

## Final checks

- `mix format --check-formatted`, `mix compile --warnings-as-errors`, `mix credo` — Expected: clean.
- The whole test suite — Expected: green; a file that failed on a lost connection or a deadlock is run again apart.
- The form at 375 px and at full width, and the cashier's cart, on pages rendered from the test database — Expected: nothing cut off. Nothing is saved on the production database.
