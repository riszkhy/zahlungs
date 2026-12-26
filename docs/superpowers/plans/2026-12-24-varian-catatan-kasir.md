# Varian dan catatan menu, bagian kasir — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A coffee store's cashier sells one menu item with its size, sugar level, extras and a note, at the right price and cost, and all of it reaches the barista on the receipt.

**Architecture:** `Zahlungs.MenuOptions` owns the option groups, which menu items they are attached to, and the one rule (`fit/2`) that says what a choice is worth and whether it still holds. `Sales`, `HeldCarts` and the cashier screen all go through it. Cart lines and sale lines are identified by product + options + note instead of by product. The options popup and the admin page are their own modules.

**Tech Stack:** Elixir, Phoenix LiveView, Ecto on MariaDB. No new dependency.

**Spec:** `docs/superpowers/specs/2026-12-24-varian-catatan-design.md`. This plan is its part 1; the QR page (part 2) gets its own plan and its own migration.

## Global Constraints

- Group: name 1-40, unique in the organization; kind `"one"` (Pilih satu) or `"many"` (Boleh beberapa); 1-20 options; at most 10 groups per menu item.
- Option: name 1-40, unique in its group (case-insensitive); `price` and `cost` whole rupiah 0-10.000.000, blank = 0; at most one preselected, only in a `"one"` group, and only with price 0.
- Note: trimmed, at most 100 characters, menu items only.
- A group without an available option doesn't apply: it asks nothing and drops what was chosen from it.
- Only menu products (`kind: "menu"`) have options. A menu item turned into goods loses its groups.
- Writing groups: admin only, by the role in the database (`{:error, :not_admin}`).
- `Sales.create_sale/3` stays the only way to record a sale; prices and costs come from the database.
- A retail store's cashier, product form for goods and receipts don't change. A menu item without options takes no extra tap.
- At most 999 per line. Goods are still one line per product before stock is taken.
- UI texts in Indonesian, LF line endings, made-up data only. Commits `type(varian-catatan): subject` + the Co-Authored-By line.

## Review Focus

1. Two lines of the same menu item, one with a promotion cap or a different price → each keeps its own price, cost and discount; the return puts nothing into stock (Task 2).
2. An option is deleted while a cart with it is on the screen, held, or being paid → never a crash, never a silent price change (Tasks 2, 3, 5).
3. Dropping an option makes two lines identical → they become one line (Task 5).
4. Crafted ids in the popup's form (another organization's option, text, two answers for "Pilih satu") → nothing is added (Tasks 1, 5).
5. Two admins save the same group at once → the later one wins whole; no mixed list (Task 1).

---

### Task 1: Option groups and the rule

**Files:**
- Create: `priv/repo/migrations/20261224120000_create_menu_options.exs`
- Create: `lib/zahlungs/menu_options.ex`, `lib/zahlungs/menu_options/{group,option,product_group}.ex`
- Modify: `lib/zahlungs/catalog.ex`
- Test: `test/zahlungs/menu_options_test.exs`, `test/support/fixtures/catalog_fixtures.ex` (`option_group_fixture/1`)

**Interfaces — produces:**
- Tables `option_groups` (organization_id, name, kind, position), `options` (option_group_id, name, price, cost, preselected, available, position), `product_option_groups` (product_id, option_group_id, unique), `sale_item_options` (sale_item_id, option_id nilify, group_name, name, price, cost), `held_cart_item_options` (held_cart_item_id, option_id nilify, group_name, name); `note` (100) on `sale_items` and `held_cart_items`.
- `list_groups() :: [%Group{options: [...], menu_count: n}]` in order; `any_groups?/0`; `get_group!(id)` with `options` and `product_ids`.
- `save_group(admin, %Group{}, attrs) :: {:ok, group} | {:error, changeset | :not_admin}`; attrs `name, kind, options: [%{id, name, price, cost, preselected, available}], product_ids`. Order of `options` = their position. An option left out is deleted.
- `delete_group(admin, id)`, `set_available(admin, option_id, boolean)`, `move_group(admin, id, :up | :down)` → `:ok | {:error, :not_admin | :not_found}`.
- `groups_for(product_ids) :: %{product_id => [%Group{}]}` (position order; every option, available or not).
- `offered(groups)`: groups that apply, with only their available options.
- `fit(groups, option_ids) :: %{options: [choice], missing: [group_name], dropped?: boolean}`; `choice = %{id, group, name, price, cost}` in group and option order.
- `defaults(groups) :: [option_id]`, `extra(choices, :price | :cost) :: Decimal`, `label(choices) :: "Besar, Extra shot"`, `clean_note(text) :: {:ok, nil | text} | {:error, :note_too_long}`.
- `Catalog.create_product/3` and `update_product/4` take `option_group_ids: [id]` (nil = leave as they are); errors land on `:option_group_ids`.

- [ ] **Step 1: Failing tests** — `"saves a group with its options in order"`, `"what a group must be"` (each limit above, message on the right field), `"saving again keeps, changes, adds and removes options"` (kept option keeps its id), `"only an admin by the role in the database"` (all four writers), `"another organization's group, option or menu can't be reached"`, `"goods can't have options, and a menu item turned goods loses them"`, `"at most 10 groups a menu item"` (from both sides), `"deleting a group leaves old rows readable"`, `"the rule"`:

```elixir
test "the rule" do
  size = group("Ukuran", "one", [{"Reguler", 0, 0}, {"Besar", 5000, 2000}])
  extra = group("Tambahan", "many", [{"Extra shot", 6000, 2500}, {"Oat milk", 8000, 5000}])
  groups = [size, extra]
  [regular, large] = ids(size)
  [shot, oat] = ids(extra)

  fit = MenuOptions.fit(groups, [oat, large, shot])
  assert MenuOptions.label(fit.options) == "Besar, Extra shot, Oat milk"
  assert Decimal.equal?(MenuOptions.extra(fit.options, :price), 19000)
  assert Decimal.equal?(MenuOptions.extra(fit.options, :cost), 9500)
  assert %{missing: [], dropped?: false} = fit

  assert %{options: [], missing: ["Ukuran"], dropped?: false} = MenuOptions.fit(groups, [])
  # two answers to "Pilih satu" are none
  assert %{options: [], missing: ["Ukuran"], dropped?: true} = MenuOptions.fit(groups, [regular, large])
  # sold out, unknown
  assert %{missing: ["Ukuran"], dropped?: true} = MenuOptions.fit([sold_out(size, large)], [large])
  assert %{dropped?: true} = MenuOptions.fit(groups, [regular, -1])
  # a group with nothing left asks nothing
  gone = size |> sold_out(regular) |> sold_out(large)
  assert MenuOptions.fit([gone], [large]) == %{options: [], missing: [], dropped?: true}
  assert MenuOptions.fit([gone], []) == %{options: [], missing: [], dropped?: false}
end
```

- [ ] **Step 2: Run** `MIX_ENV=test mix test test/zahlungs/menu_options_test.exs` — Expected: FAIL, `MenuOptions` undefined.
- [ ] **Step 3: Migration** (`change/0`, reversible). `option_groups` unique on `[:organization_id, :name]`; no unique index on option names (the whole list is checked under the group's lock, and swapping two names must work).
- [ ] **Step 4: Implement.** `save_group/3` locks the group row (`FOR UPDATE`), reads its options inside the transaction, and ignores option ids that aren't the group's. Queries start at a table with `organization_id` (`Group`, `Product`), because the repo's guard checks the root table only.
- [ ] **Step 5: Run** the same command — Expected: PASS. Run `test/zahlungs/catalog_test.exs` — Expected: PASS.
- [ ] **Step 6: Commit** `feat(varian-catatan): option groups for menu items`.

### Task 2: Selling with options and a note

**Files:**
- Create: `lib/zahlungs/sales/sale_item_option.ex`
- Modify: `lib/zahlungs/sales.ex`, `lib/zahlungs/sales/sale_item.ex`
- Test: `test/zahlungs/sales_options_test.exs`

**Interfaces:**
- Consumes: Task 1's `groups_for/1`, `fit/2`, `extra/2`, `clean_note/1`.
- Produces: cart lines `%{product_id, quantity}` may carry `option_ids: [id]` and `note: text`. New errors `{:error, {:options_changed, product_name}}` and `{:error, :note_too_long}`. A returned or fetched sale has `items: [:product, :options]`; `%SaleItem{note, options: [%SaleItemOption{group_name, name, price, cost}]}`.

- [ ] **Step 1: Failing tests** — `"price and cost include the options"` (menu 18000/7000, Besar +5000/2000, Extra shot +6000/2500, qty 2: unit 29000, cost 11500, total 58000, two `sale_item_options`), `"a percent promotion covers the options, a rupiah one doesn't change"` (10% of 29000 = 2900 each; Rp 2.000 each = 2000 each), `"the same choice is one line, another note is another"`, `"goods asked for twice are one line and one stock change"`, `"refused"` (missing choice, another menu's option, another organization's, sold out, two for one group, an option on goods, 101-character note), `"999 is per line"`, `"a sale stays as it was when its group is changed or deleted"`, `"returning and voiding work as before"`, `"profit counts the options' cost"` (through the report function that uses `purchase_price`).
- [ ] **Step 2: Run** `MIX_ENV=test mix test test/zahlungs/sales_options_test.exs` — Expected: FAIL.
- [ ] **Step 3: Implement.** `build_items/1` loads products and groups first, then merges lines by `{product_id, option ids, note}` (goods: by product, note dropped), numbers them (`line`) in product order (stock rows are then always locked in the same order), and keeps the `fit`. The option check runs in the `:menu` step, after `:not_sold_here`. Multi keys become `{:item, line}` / `{:stock, line}`; options are inserted right after their item.
- [ ] **Step 4: Run** it with `test/zahlungs/sales_test.exs` and `test/zahlungs/table_orders_test.exs` — Expected: PASS.
- [ ] **Step 5: Commit** `feat(varian-catatan): sell menu items with options and a note`.

### Task 3: Tunda keeps options and notes

**Files:**
- Create: `lib/zahlungs/held_carts/held_cart_item_option.ex`
- Modify: `lib/zahlungs/held_carts.ex`, `lib/zahlungs/held_carts/held_cart_item.ex`
- Test: `test/zahlungs/held_carts_options_test.exs`

**Interfaces:**
- Consumes: Task 1.
- Produces: `hold/3` items may carry `options: [%{id, group, name}]` and `note`. `resume/2,3` items are `%{product, quantity, options: [choice], missing: [group_name], dropped: [name], note}`. `list/1` totals include the options still available.

- [ ] **Step 1: Failing tests** — `"options and the note come back, at today's prices"`, `"a sold-out or deleted option is dropped by name, and its group asks again"`, `"a group that no longer applies asks nothing"`, `"an option deleted before holding is kept by name only"`, `"an incomplete line can be held"`, `"the list's total counts the options"`.
- [ ] **Step 2: Run** `MIX_ENV=test mix test test/zahlungs/held_carts_options_test.exs` — Expected: FAIL.
- [ ] **Step 3: Implement**, then run it with `test/zahlungs/held_carts_test.exs` — Expected: PASS.
- [ ] **Step 4: Commit** `feat(varian-catatan): held carts keep options and notes`.

### Task 4: The admin's pages

**Files:**
- Create: `lib/zahlungs_web/live/option_group_live/index.ex`, `lib/zahlungs_web/live/option_group_live/form.ex` (function component + pure form state)
- Modify: `lib/zahlungs_web/router.ex` (admin `live_session`: `/products/options`, `/products/options/new`, `/products/options/:id/edit`), `lib/zahlungs_web/live/product_live/{index,form_component}.ex`, `lib/zahlungs/stores.ex`
- Test: `test/zahlungs_web/live/option_group_live_test.exs`

**Interfaces:**
- Consumes: Task 1.
- Produces: `Stores.any_coffee?() :: boolean` (the organization is a coffee shop, or one of its active stores is).

- [ ] **Step 1: Failing tests** — access (`get/2`: guest, cashier, admin), the list (name, kind, options with price, "(habis)", number of menu items), adding a group with three options and two menu items, a wrong amount ("1500,5" and "-1000") kept as typed with its message, moving and removing rows, "Pilih semua" per category, Habis/Tersedia from the list, delete asks first and names the number of menu items, a role taken away meanwhile, "Pilihan menu" on /products only with a coffee store, the product form's Pilihan section only for Menu and only with groups.
- [ ] **Step 2: Run** — Expected: FAIL (no route).
- [ ] **Step 3: Implement** with MD3 components. Money fields use `AmountInput.strict/1` and the `MoneyInput` hook with `data-strict`. Option rows carry a stable key, so moving or removing one never mixes up the others.
- [ ] **Step 4: Run** it with the `product_live` tests — Expected: PASS.
- [ ] **Step 5: Commit** `feat(varian-catatan): Pilihan menu page and the product form`.

### Task 5: The cashier screen

**Files:**
- Create: `lib/zahlungs_web/live/cashier_live/cart.ex` (pure cart lines), `lib/zahlungs_web/live/cashier_live/option_picker.ex` (popup + its state)
- Modify: `lib/zahlungs_web/live/cashier_live.ex`
- Test: `test/zahlungs_web/live/cashier_live/cart_test.exs`, `test/zahlungs_web/live/cashier_options_test.exs`

**Interfaces:**
- Consumes: Tasks 1-3.
- Produces: `Cart.line(product, quantity, fit \\ nil, note \\ nil)`, `Cart.add(cart, line)` (merges equal lines, capped at `stock`), `Cart.replace(cart, id, line, count)`, `Cart.set_quantity/3`, `Cart.remove/2`, `Cart.refresh(cart, products, groups) :: {cart, dropped :: [{menu, [option]}]}`. A line's `id` is text; for a product without options or note it is the product id, so `inc`/`dec`/`remove` keep their params.
- Events `pick_change`, `pick_submit`, `pick_cancel`, `edit_line`.

- [ ] **Step 1: Failing tests** — cart: merging, the 999 cap, replacing all or one, a refresh that drops an option and joins two lines. Screen: a tap on a menu item with options opens the popup with defaults chosen; without options it goes straight in; a scanned SKU opens it too; Tambah is off and names the missing group; the button's price follows options and promotion; crafted ids add nothing; two different choices are two lines, the same twice is one of 2; Ubah for all and for one; a note on a menu item without options; goods have no Ubah; Bayar is off while a line is incomplete; a sale records options and note; an option turned off before Bayar and before the confirmation → the line is marked, the total is new, nothing is sold; Tunda and Lanjutkan; a taken table order starts with the defaults and marks the rest; a retail store's cart HTML has no Ubah and no Catatan.
- [ ] **Step 2: Run** — Expected: FAIL.
- [ ] **Step 3: Implement.** Which tiles have options is read with the tiles (one query, coffee stores only). The popup's answer is checked against the database again before it enters the cart. `review_checkout` refreshes a cart that has menu items and opens the confirmation only when nothing changed.
- [ ] **Step 4: Run** both files with `cashier_live_test.exs` and `cashier_table_orders_test.exs` — Expected: PASS.
- [ ] **Step 5: Commit** `feat(varian-catatan): choose options and notes on the cashier screen`.

### Task 6: Receipts and documentation

**Files:**
- Modify: `lib/zahlungs_web/components/core_components.ex` (`sale_receipt/1`), `lib/zahlungs_web/controllers/receipt_html/show.html.heex`, `CLAUDE.md`, `docs/IA.md`
- Test: `test/zahlungs_web/controllers/receipt_options_test.exs`

- [ ] **Step 1: Failing tests** — the printed receipt and the sale detail show "Besar, Extra shot" and "Catatan: es sedikit" under the menu item, without a price per option; a sale without them prints exactly as before.
- [ ] **Step 2: Run** — Expected: FAIL. **Step 3: Implement**; run — Expected: PASS.
- [ ] **Step 4: Documentation**, then commit `docs(varian-catatan): receipts, project notes and sitemap`.

## Final checks

- `mix format --check-formatted`, `mix credo`, `MIX_ENV=test mix compile --warnings-as-errors --force` — Expected: clean.
- The full suite — Expected: 0 failures.
- The migration back and forward on the test database — Expected: both succeed.
- Then the dev migration (approved by the user, after the tests pass) and a look at the screens in the browser, reading only.
