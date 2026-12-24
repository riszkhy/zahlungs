# Varian dan catatan menu, halaman QR — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A customer who orders from a table's QR code chooses size, sugar, extras and a note themselves, and the cashier gets the order complete.

**Architecture:** `Zahlungs.TableOrders` takes order lines with option ids and a note and checks them with `MenuOptions.fit/2`, the same rule as the cashier. The page stays a plain form without JavaScript: `ZahlungsWeb.TableOrderForm` holds what was typed as plain data (one or more entries per menu item) and the template only draws it. Taking an order fills the cart through `CashierLive.Cart` as before.

**Tech Stack:** Elixir, Phoenix controller + HEEx, Ecto on MariaDB. No new dependency, no JavaScript.

**Spec:** `docs/superpowers/specs/2026-12-24-varian-catatan-design.md`, section "Pesan meja (bagian kedua)". Part 1 (the cashier) is on master.

## Global Constraints

- The page works without login and without JavaScript; everything about the shop comes from the token.
- Limits stay: 1-20 per line, 20 lines per order, 5 waiting orders per table, 10 orders per address and table per 10 minutes. "Tambah dengan pilihan lain" neither sends an order nor counts for that limit.
- Note: `MenuOptions.clean_note/1`, at most 100 characters. Options: `MenuOptions.fit/2`; never a second rule.
- No prices are stored on a table order. "mulai" = the menu price + the cheapest available answer of each "Pilih satu" group, after today's promotions.
- What was typed is never lost on a refused order, and nothing is left out silently.
- An option copy has no foreign key to `options` (as in part 1).
- UI texts in Indonesian, LF line endings, made-up data only. Commits `type(varian-qr): subject` + the Co-Authored-By line. Tests that write tables are `async: false`.

## Review Focus

1. A page opened before the update sends `items[12]=2` → still an order, or a clear question, never an error page (Tasks 1, 2).
2. An option or a default is sold out, deleted or added between opening the page and sending → the customer is told which item, nothing typed is lost, and untouched items aren't complained about (Tasks 1, 2).
3. A radio can't be unticked without JavaScript → typing 0 takes the item out (Task 1).
4. Crafted input: options of another item or organization, lists where text belongs, 10,000 entries, huge ids → refused, no crash (Tasks 1, 2).
5. An order whose option is sold out before it is taken → the line is marked, the name is told, no default is put in its place (Task 3).

---

### Task 1: Orders keep options and notes

**Files:**
- Create: `priv/repo/migrations/20261224130000_add_options_to_table_orders.exs`, `lib/zahlungs/table_orders/item_option.ex`
- Modify: `lib/zahlungs/table_orders.ex`, `lib/zahlungs/table_orders/item.ex`
- Test: `test/zahlungs/table_order_options_test.exs`

**Interfaces:**
- Consumes: `MenuOptions.groups_for/1`, `offered/1`, `fit/2`, `defaults/1`, `clean_note/1`; `menu_fixture/1`, `option_group_fixture/1`, `option_id/2`.
- Produces: `TableOrders.place(token, name, lines)` where `lines` is a list of `%{product_id, quantity, option_ids, note}` (text or integers; `option_ids`, `note` optional) or, as before, a map of product id to quantity. New errors: `{:quantity_needed, name}`, `{:options_missing, name, [group_name]}`, `{:options_changed, name}`, `:note_too_long`. `Item` gains `note` and `has_many :options` (`ItemOption`: `option_id`, `name`), preloaded by `place/3`, `take/2`, `list_open/1`. `TableOrders.menu(store)` rows gain `groups` (offered) and `from?` (whether a choice can make it dearer); `price` is the cheapest one.

- [ ] **Step 1: Failing tests** — an order keeps its option names (in group order) and trimmed note; two lines of one product with different options are two items; options of another menu item, of another organization, sold out → `{:options_changed, "Es Kopi Susu"}`; "Pilih satu" without an answer → `{:options_missing, "Es Kopi Susu", ["Ukuran"]}`; a 101-character note → `:note_too_long`; a blank quantity with a note or a non-default option → `{:quantity_needed, "Es Kopi Susu"}`; blank with only the defaults, with a default that is gone, or `"0"` with anything → left out; 21 lines → `:too_many_lines`; a map of quantities still works. `menu/1`: 18.000 with Reguler 0 / Besar 5.000 → 18.000 and `from?`; a "Pilih satu" group whose cheapest is 3.000 → 21.000; 10% off → 18.900; only free options → not `from?`; every option sold out → no groups.
- [ ] **Step 2: Run** — Expected: FAIL. **Step 3:** migration (`up`/`down`: `table_order_item_options` with `table_order_item_id` → delete_all, `option_id` bigint, `name` 40; `note` 100 on `table_order_items`), schema, context.
- [ ] **Step 4: Run** with `test/zahlungs/table_orders_test.exs` — Expected: PASS. Migration back and forward on the test database — Expected: both succeed.
- [ ] **Step 5: Commit** `feat(varian-qr): table orders keep options and notes`.

### Task 2: The page

**Files:**
- Create: `lib/zahlungs_web/table_order_form.ex`
- Modify: `lib/zahlungs_web/controllers/table_order_controller.ex`, `lib/zahlungs_web/controllers/table_order_html.ex`, `lib/zahlungs_web/controllers/table_order_html/show.html.heex`
- Test: `test/zahlungs_web/table_order_form_test.exs`, `test/zahlungs_web/controllers/table_order_options_test.exs`, one name in `table_order_controller_test.exs`

**Interfaces:**
- Consumes: Task 1.
- Produces: `TableOrderForm.read(params)` → `%TableOrderForm{name, entries: %{key => %{quantity, note, picks}}}` from `items[<key>][quantity|note|pick][<group id>]`, key = `"12"`, `"12-2"`, …; a plain `items[12]=2` is read as a quantity. `entries(form, product_id, groups)` → `[{key, entry}]` in order, at least one, an untouched one with the defaults; `more(form, product_id)` adds the next key (at most 20 per item); `touched?(form, product_id)`; `lines(form)` for `place/3`.

- [ ] **Step 1: Failing tests** — `read/1` with plain, nested and crafted params; `more/2`; `entries/3`. Page: a menu item with options is a closed `<details>` with "mulai Rp 18.000", its radios and checkboxes, "Catatan", a quantity; the default is ticked, sold-out options aren't there; an item without options has its quantity outside and a note that opens; `more` returns 200 with a second entry, everything typed, no order and no throttle count; a refused order names the item ("Pilih Ukuran untuk Es Kopi Susu.", "Isi jumlah untuk Es Kopi Susu, atau 0 bila tidak jadi.", "Pilihan Es Kopi Susu berubah. Periksa lagi.", "Catatan paling banyak 100 huruf.") and keeps what was typed, the item open; a good one is stored and redirects.
- [ ] **Step 2: Run** — Expected: FAIL. **Step 3: Implement.** No `required` on radios (a closed `<details>` would block sending without a word); "Tambah dengan pilihan lain" is a submit button `name="more"` with `formnovalidate` and a `formaction` ending in the item's anchor.
- [ ] **Step 4: Run** both files and `table_order_controller_test.exs` — Expected: PASS. **Step 5: Commit** `feat(varian-qr): customers choose options and notes from the QR page`.

### Task 3: The cashier's side

**Files:**
- Modify: `lib/zahlungs_web/live/cashier_live.ex` (table orders panel, `fill_table_order/2`)
- Test: `test/zahlungs_web/live/cashier_table_options_test.exs`

**Interfaces:**
- Consumes: Task 1; `Cart.line/4`, `Cart.merge/1`, `Cart.lost/2`, `dropped_message/1`.

- [ ] **Step 1: Failing tests** — the panel shows "2× Es Kopi Susu", "Besar, Extra shot", "Catatan: es sedikit"; Ambil fills the cart complete and the sale carries options and note; an option sold out since → the line says "Pilih Ukuran", the flash names "Es Kopi Susu: Besar sudah tidak ada.", no default in its place; a sold-out extra is dropped and named; an order without choices (placed before the group existed) starts with the defaults; two lines that become the same are one line, without "Sebagian item sudah tidak dijual."
- [ ] **Step 2: Run** — Expected: FAIL. **Step 3: Implement**; run with `cashier_table_orders_test.exs` — Expected: PASS. **Step 4: Commit** `feat(varian-qr): the cashier takes orders with their options`.

### Task 4: Documentation

- [ ] `CLAUDE.md` (table list, `TableOrders`, `MenuOptions`, the table orders paragraph) and `docs/IA.md`; the spec's status. Commit `docs(varian-qr): options on the QR page`.

## Final checks

- `mix format --check-formatted`, `mix credo --all`, `MIX_ENV=test mix compile --warnings-as-errors --force` — Expected: clean.
- The full suite — Expected: 0 failures. The migration back and forward on the test database — Expected: both succeed.
- One fresh whole-branch review, one fix pass, the suite again.
- Then the dev migration and the merge and push to master (all approved by the user, after the tests pass), and a look at the page.
