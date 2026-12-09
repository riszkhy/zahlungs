# Mode kedai kopi, tahap 1 — Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A store can be a coffee shop (`coffee`) or a shop (`retail`); products are goods (stocked) or menu (no stock); a coffee store's cashier sells menu items from an image grid, through the one existing sale path.

**Architecture:** Four new columns (`organizations.business_type`, `stores.business_type`, `products.kind`, `sale_items.stocked`). `Stores.business_type/1` gives a store's effective type. A menu product's virtual `stock` is the constant `Product.menu_max_quantity()` (999), so the cart cap, the held-cart fit and the `in_stock` filter work unchanged; stock reports filter `kind == "goods"` in SQL. `Sales.create_sale/3` skips the stock decrement for menu items, refuses them in a retail store and above 999, and snapshots `stocked`; return/void restore only stocked items.

**Tech Stack:** Elixir 1.18, Phoenix 1.8, LiveView 1.2, Ecto + MyXQL, Tailwind with MD3 tokens.

**Spec:** `docs/superpowers/specs/2026-12-09-fnb-kedai-kopi-design.md`

## Global Constraints

- Values stored in English: `business_type` ∈ `"retail" | "coffee"`, `kind` ∈ `"goods" | "menu"`; screen text "Toko" / "Kedai kopi", "Barang (punya stok)" / "Menu (tanpa stok)".
- Existing organizations → `"retail"`; existing stores → `NULL` (follow organization); existing products → `"goods"`; existing `sale_items.stocked` → `true`. Migrations reversible.
- LiveViews/controllers call contexts only; the type of a store is never taken from params; the sale's store is the locked shift's store.
- Menu quantity cap: 999 per line, on screen and in `create_sale/3` (`{:error, :quantity_too_large}`).
- Exact error atoms: `{:error, {:not_sold_here, product_name}}`, `{:error, :quantity_too_large}`, `{:error, :not_admin}`, `{:error, :open_shift}`.
- Exact copy: "Produk ini hanya dijual di kedai.", "Tidak bisa diubah selama ada shift yang masih buka di cabang ini.", "Berlaku untuk semua cabang. Bisa diubah per cabang nanti.", "Menu tidak punya stok, barcode, atau titip jual. Foto disarankan untuk tampil di kasir.", "Habis".
- UI text Indonesian; code, comments, commits English. Commit subject `feat(fnb-kedai-kopi): …`, ending `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- No new dependencies. LiveView tests through `ZahlungsWeb.LiveDriver` (no `lazy_html`); assertions independent of HTML attribute order.
- The dev DB holds real data: tests, seeds and docs use made-up names and numbers.
- Stop the dev server before the full suite (MySQL deadlocks).

## Review Focus

1. An admin whose navbar store differs from the open shift's store: the cashier mode follows the shift's store (test in Task 8).
2. A product switched goods → menu after it was sold: returning that old sale still restores its stock, by the `stocked` snapshot (test in Task 3).
3. A held cart with a menu item resumed in a store that is now retail: the item is dropped and counted in `adjusted` (test in Task 4).
4. A menu product with leftover `product_stocks` rows (it used to be goods): it never shows in the stock report, low stock, or Home, and 999 is never summed as stock (test in Task 2).
5. Adding the same menu tile 1000 times / typing 1000: the cart stops at 999 and `create_sale/3` refuses 1000 (tests in Tasks 3 and 8).

---

### Task 1: Columns, schemas and `Stores.business_type/1`

**Files:**
- Create: `priv/repo/migrations/20261209100000_add_business_type_and_product_kind.exs`
- Modify: `lib/zahlungs/organizations/organization.ex`, `lib/zahlungs/stores/store.ex`, `lib/zahlungs/stores.ex`, `lib/zahlungs/catalog/product.ex`, `lib/zahlungs/sales/sale_item.ex`
- Test: `test/zahlungs/stores_test.exs`, `test/zahlungs/catalog_test.exs`

**Interfaces:**
- Produces: `Zahlungs.Stores.business_type(%Store{}) :: "retail" | "coffee"`; `Zahlungs.Stores.business_types() :: [{"Toko", "retail"}, {"Kedai kopi", "coffee"}]`; `Product.menu?(%Product{}) :: boolean`; `Product.menu_max_quantity() :: 999`; schema fields `Organization.business_type`, `Store.business_type` (nil = follow), `Product.kind`, `SaleItem.stocked`.

- [ ] **Step 1: Write the failing tests**

```elixir
# stores_test.exs
test "a store follows its organization's type until it has its own" do
  store = store_fixture()
  assert Stores.business_type(store) == "retail"
  {:ok, store} = Stores.update_store(store, %{business_type: "coffee"})
  assert Stores.business_type(store) == "coffee"
  assert {:error, cs} = Stores.update_store(store, %{business_type: "bar"})
  assert errors_on(cs)[:business_type]
end

# catalog_test.exs
test "a menu product loses barcode and consignment" do
  supplier = supplier_fixture()
  p = product_fixture(%{kind: "menu", barcode: "8990001", consignment: true, supplier_id: supplier.id})
  assert p.kind == "menu" and is_nil(p.barcode) and p.consignment == false
  assert product_fixture().kind == "goods"
end
```

- [ ] **Step 2: Run them**

Run: `mix test test/zahlungs/stores_test.exs test/zahlungs/catalog_test.exs`
Expected: FAIL (unknown field `business_type` / `kind`).

- [ ] **Step 3: Implement**

Migration: `organizations.business_type` string(16) not null default `"retail"`; `stores.business_type` string(16) null; `products.kind` string(16) not null default `"goods"`; `sale_items.stocked` boolean not null default true. Casts and `validate_inclusion` in `Store.changeset/2` (nil allowed) and `Product.changeset/2`; a menu changeset puts `barcode: nil`, `consignment: false` after casting. `Stores.business_type/1` = the store's value, else its organization's (read `Organization` by `store.organization_id`).

- [ ] **Step 4: Run them**

Run: same as Step 2. Expected: PASS.

- [ ] **Step 5: Commit** — `feat(fnb-kedai-kopi): business type and product kind columns`

---

### Task 2: Catalog treats menu as always available

**Files:**
- Modify: `lib/zahlungs/catalog.ex` (`with_stock/1`, `filter_in_stock/2`, `base_query/2`, `list_low_stock_products/2`, `stock_report/2`, `put_stock/3`)
- Test: `test/zahlungs/catalog_test.exs`

**Interfaces:**
- Consumes: Task 1 fields, `Product.menu_max_quantity/0`.
- Produces: `Catalog.list_products(scope, kind: "goods" | "menu" | nil)`; menu products come back with `stock == 999`.

- [ ] **Step 1: Write the failing tests**

```elixir
test "a menu product is always available and never in the stock figures" do
  menu = product_fixture(%{kind: "menu", stock: 0})
  scope = store_scope()
  assert Catalog.get_product!(scope, menu.id).stock == 999
  assert menu.id in ids(Catalog.list_products(scope, in_stock: true))
  refute menu.id in ids(Catalog.list_products(scope, kind: "goods"))
  refute menu.id in ids(Catalog.list_low_stock_products(scope))
  report = Catalog.stock_report(scope)
  refute menu.id in ids(report.out_of_stock)
end

test "goods turned menu keeps its stock row out of every figure" do
  p = product_fixture(%{stock: 3})
  {:ok, _} = Catalog.update_product(store_scope(), p, %{kind: "menu"})
  report = Catalog.stock_report(store_scope(), 5)
  refute p.id in ids(report.low_stock)
  assert stock_of(p) == 999
end

test "saving a menu product writes no stock row" do
  menu = product_fixture(%{kind: "menu", stock: 7})
  assert Repo.all(from s in ProductStock, where: s.product_id == ^menu.id) == []
end
```

(`ids/1` = `Enum.map(list, & &1.id)`; compare the report summary only in the tests that already do.)

- [ ] **Step 2: Run them** — `mix test test/zahlungs/catalog_test.exs` — Expected: FAIL.

- [ ] **Step 3: Implement**

`with_stock/1` selects `stock` as 999 when `p.kind == "menu"` (SQL `CASE`, or `fragment`), else the joined stock. `filter_in_stock(true)` keeps `kind == "menu"` rows. New option `kind:` filters `p.kind`. Low stock and every part of `stock_report/2` add `p.kind == "goods"`. `put_stock/3` does nothing for a menu changeset.

- [ ] **Step 4: Run them** — same command — Expected: PASS.

- [ ] **Step 5: Commit** — `feat(fnb-kedai-kopi): menu products are always available`

---

### Task 3: Selling, returning and voiding menu items

**Files:**
- Modify: `lib/zahlungs/sales.ex` (`build_items/1`, the `do_create_sale` multi, `insert_items_and_decrement_stock/2`, `restore_stock/2`)
- Test: `test/zahlungs/sales_test.exs`

**Interfaces:**
- Consumes: Tasks 1–2; `Stores.business_type/1` on the `:store` multi step.
- Produces: `create_sale/3` errors `{:error, {:not_sold_here, name}}`, `{:error, :quantity_too_large}`; `sale_items.stocked`.

- [ ] **Step 1: Write the failing tests** (a coffee store: `store_fixture(%{business_type: "coffee"})` and a cashier of it on shift)

```elixir
test "a menu item sells in a coffee store without touching stock" do
  menu = product_fixture(%{kind: "menu"})
  {:ok, sale} = Sales.create_sale(coffee_cashier, [%{product_id: menu.id, quantity: 3}], cash(3000))
  assert [%{stocked: false, quantity: 3}] = sale.items
  assert Repo.all(from s in ProductStock, where: s.product_id == ^menu.id) == []
end

test "goods still need stock in a coffee store" do
  goods = product_fixture(%{stock: 1})
  assert {:error, {:insufficient_stock, _}} =
           Sales.create_sale(coffee_cashier, [%{product_id: goods.id, quantity: 2}], cash(2000))
end

test "a menu item is refused in a retail store" do
  menu = product_fixture(%{kind: "menu", name: "Es kopi susu"})
  assert {:error, {:not_sold_here, "Es kopi susu"}} =
           Sales.create_sale(user_on_shift_fixture(), [%{product_id: menu.id, quantity: 1}], cash(1000))
end

test "more than 999 of a menu item is refused" do
  menu = product_fixture(%{kind: "menu"})
  assert {:error, :quantity_too_large} =
           Sales.create_sale(coffee_cashier, [%{product_id: menu.id, quantity: 1000}], cash(1_000_000))
end

test "returning and voiding restore only stocked items" do
  # sale of 1 menu + 2 goods in a coffee store, then return → goods stock back, no menu row
  # same for void_sale/3
end

test "goods turned menu after the sale still come back on return" do
  # sell 2 goods, update the product to kind "menu", return the sale → stock_of(goods) == before
end
```

(`cash(n)` = the payment map the existing tests use; reuse their helper.)

- [ ] **Step 2: Run them** — `mix test test/zahlungs/sales_test.exs` — Expected: FAIL.

- [ ] **Step 3: Implement**

`build_items/1` adds `kind` to each item. A new multi step after `:store` refuses a menu item when `Stores.business_type(store) == "retail"` and a menu quantity above `Product.menu_max_quantity()`. Insert `stocked: item.kind == "goods"`; run the guarded decrement only for goods. `restore_stock/2` skips items with `stocked == false`.

- [ ] **Step 4: Run them** — same command — Expected: PASS.

- [ ] **Step 5: Commit** — `feat(fnb-kedai-kopi): sell menu items without stock`

---

### Task 4: Held carts

**Files:**
- Modify: `lib/zahlungs/held_carts.ex` (`take/2` → `fit/2`)
- Test: `test/zahlungs/held_carts_test.exs`

**Interfaces:**
- Consumes: Tasks 1–2 (`stock == 999` for menu), `Stores.business_type/1`.

- [ ] **Step 1: Write the failing tests**

```elixir
test "a held menu item comes back whole in a coffee store" # quantity 5 → 5, adjusted 0
test "a held menu item is dropped once its store is retail" do
  # hold in a coffee store, close the shift, update_store(business_type: "retail"),
  # open a shift, resume → items == [], adjusted == 1
end
```

- [ ] **Step 2: Run them** — `mix test test/zahlungs/held_carts_test.exs` — Expected: the second FAILS (the first may pass already through Task 2's 999; keep it as a guard).

- [ ] **Step 3: Implement** — `fit/2` drops menu products when the store's type is `"retail"` (count in `adjusted`); otherwise unchanged.

- [ ] **Step 4: Run them** — same command — Expected: PASS.

- [ ] **Step 5: Commit** — `feat(fnb-kedai-kopi): held carts know menu items`

---

### Task 5: Setting the type (contexts)

**Files:**
- Modify: `lib/zahlungs/stores.ex` (`update_store/2`), `lib/zahlungs/organizations.ex` (`register/1`, new `set_business_type/2`), `lib/zahlungs/organizations/signup.ex`, `lib/zahlungs/organizations/organization.ex`
- Test: `test/zahlungs/stores_test.exs`, `test/zahlungs/organizations_test.exs`

**Interfaces:**
- Produces: `Organizations.set_business_type(%User{}, type) :: {:ok, %Organization{}} | {:error, :not_admin | :open_shift | %Ecto.Changeset{}}`; `Signup.business_type` field (default `"retail"`, inclusion-validated); `Organizations.business_type(org_id) :: String.t()`.

- [ ] **Step 1: Write the failing tests**

```elixir
test "a store's type can't change while it has an open shift" do
  # user of store on shift; update_store(store, %{business_type: "coffee"})
  # → {:error, cs}, errors_on(cs).business_type == ["Tidak bisa diubah selama ada shift yang masih buka di cabang ini."]
  # other fields still save while the shift is open
end

test "only an admin sets the organization's type, and not while a following store has an open shift" do
  # cashier → {:error, :not_admin} (role read from the database)
  # admin, a NULL store with an open shift → {:error, :open_shift}
  # a store with its own type and an open shift does not block
  # otherwise {:ok, org} and Stores.business_type(following_store) == "coffee"
end

test "signing up as a coffee shop" do
  {:ok, %{organization: org, store: store}} = Organizations.register(valid_signup(%{business_type: "coffee"}))
  assert org.business_type == "coffee" and is_nil(store.business_type)
  assert store.name == "Kedai Utama"
end
```

- [ ] **Step 2: Run them** — `mix test test/zahlungs/stores_test.exs test/zahlungs/organizations_test.exs` — Expected: FAIL.

- [ ] **Step 3: Implement**

`update_store/2`: when the changeset changes the effective type, inside a transaction lock the store row and refuse with the copy above if an open shift exists in it. `set_business_type/2`: reload the user (role from DB), lock the organization, refuse `:open_shift` if any store with `business_type IS NULL` has an open shift. `register/1` saves the type; a coffee sign-up's first store is "Kedai Utama", code "KU" (retail stays "Toko Utama", "TU").

- [ ] **Step 4: Run them** — same command — Expected: PASS.

- [ ] **Step 5: Commit** — `feat(fnb-kedai-kopi): set the business type per organization and store`

---

### Task 6: Setting the type (pages)

**Files:**
- Modify: `lib/zahlungs_web/controllers/signup_html/new.html.heex`, `lib/zahlungs_web/live/store_live/form_fields.ex`, `lib/zahlungs_web/live/store_live/index.ex`
- Test: `test/zahlungs_web/controllers/signup_controller_test.exs`, `test/zahlungs_web/live/store_live_test.exs`

**Interfaces:**
- Consumes: Task 5.

- [ ] **Step 1: Write the failing tests**

```elixir
# signup: GET /signup shows two radio cards name="signup[business_type]" (values retail, coffee; retail checked)
#   and "Berlaku untuk semua cabang. Bisa diubah per cabang nanti."; POST with coffee → org.business_type == "coffee"
# store form (index and /admin/stores/register): select name="store[business_type]" with options
#   "" = "Ikut organisasi (Toko)", "retail" = "Toko", "coffee" = "Kedai kopi"
# /admin/stores: card "Jenis usaha bawaan" with Toko / Kedai kopi + Simpan; event "save_business_type"
#   sets it; with :open_shift shows flash error "Tidak bisa diubah selama ada shift yang masih buka di cabang ini."
# a store row shows its effective type ("Kedai kopi" / "Toko")
```

- [ ] **Step 2: Run them** — `mix test test/zahlungs_web/controllers/signup_controller_test.exs test/zahlungs_web/live/store_live_test.exs` — Expected: FAIL.

- [ ] **Step 3: Implement** — these pages keep their current (non-MD3) style; the radio cards are two labelled `<input type="radio">` in bordered boxes with the mockup's titles and one-line descriptions ("Barang berstok, scan barcode" / "Menu racikan, bayar di kasir").

- [ ] **Step 4: Run them** — same command — Expected: PASS.

- [ ] **Step 5: Commit** — `feat(fnb-kedai-kopi): choose the business type at sign-up and per store`

---

### Task 7: Product pages

**Files:**
- Modify: `lib/zahlungs_web/live/product_live/form_component.ex`, `lib/zahlungs_web/live/product_live/index.ex`, `lib/zahlungs_web/live/catalog_live.ex`
- Test: `test/zahlungs_web/live/product_live_test.exs`, `test/zahlungs_web/live/catalog_live_test.exs`

**Interfaces:**
- Consumes: Tasks 1–2, `Organizations.business_type/1`.

- [ ] **Step 1: Write the failing tests**

```elixir
# form: radio/segmented name="product[kind]" values goods/menu labelled
#   "Barang (punya stok)" / "Menu (tanpa stok)"; a new product defaults to "menu" in a coffee
#   organization and "goods" in a retail one
# with kind=menu (validate event): no barcode, camera, consignment or stock fields; shows
#   "Menu tidak punya stok, barcode, atau titip jual. Foto disarankan untuk tampil di kasir."
# list: a menu row shows "Menu" and "—" in the stock column (also in "all stores");
#   filter param kind=menu|goods narrows the list
# /catalog: a menu product shows "Menu" instead of a stock badge and stays with "In stock only"
```

- [ ] **Step 2: Run them** — `mix test test/zahlungs_web/live/product_live_test.exs test/zahlungs_web/live/catalog_live_test.exs` — Expected: FAIL.

- [ ] **Step 3: Implement** — keep each page's current style.

- [ ] **Step 4: Run them** — same command — Expected: PASS.

- [ ] **Step 5: Commit** — `feat(fnb-kedai-kopi): menu products in the product pages`

---

### Task 8: Cashier modes, docs

**Files:**
- Modify: `lib/zahlungs_web/live/cashier_live.ex`, `lib/zahlungs_web/components/md_components.ex` (an icon for a tile without photo, e.g. `icon_path("coffee")`), `CLAUDE.md`, `priv/repo/seeds.exs` (optional dev menu with made-up names)
- Test: `test/zahlungs_web/live/cashier_live_test.exs`

**Interfaces:**
- Consumes: Tasks 1–4; assign `@business_type` = `Stores.business_type(sale_scope.store)` when a shift is open.

- [ ] **Step 1: Write the failing tests**

```elixir
# retail store: menu tiles never listed (kind: "goods"); "scan" of a menu SKU → flash
#   "Produk ini hanya dijual di kedai.", cart unchanged
# coffee store: tiles list menu and goods; a goods tile with stock 0 shows "Habis" and is a
#   disabled button; "add" of it leaves the cart empty; a menu tile shows its image_url
#   (or the icon) and no "Stok"; the camera button and "Point the camera at a barcode." are
#   absent; "scan" (Enter in the search box) of a goods barcode still adds it
# menu cap: 1000 × "add" of one menu tile → quantity 999
# an admin whose navbar store is retail but whose open shift is in a coffee store gets the
#   coffee screen (and the reverse)
# confirm_checkout with {:not_sold_here, name} / :quantity_too_large shows an Indonesian flash
```

- [ ] **Step 2: Run them** — `mix test test/zahlungs_web/live/cashier_live_test.exs` — Expected: FAIL.

- [ ] **Step 3: Implement**

`load_products/1`: retail → `kind: "goods", in_stock: true` (as now); coffee → no `in_stock`, so sold-out goods come back to show "Habis". `add` and `scan` refuse a goods product with stock ≤ 0 (existing message) and, in retail, any menu product (copy above). Tile: photo (`image_url`, `object-cover`) or icon on top, MD3 classes as the current tiles. `error_message/1` gains the two new errors. Update `CLAUDE.md` (tables list, Multi-store/business type, `products.kind`, `sale_items.stocked`, the 999 cap).

- [ ] **Step 4: Run them, then everything**

Run: `mix test test/zahlungs_web/live/cashier_live_test.exs`, then (dev server stopped) `mix compile --warnings-as-errors && mix format --check-formatted && mix credo && mix test`
Expected: PASS, 0 failures, credo no issues.

- [ ] **Step 5: Commit** — `feat(fnb-kedai-kopi): coffee shop cashier`
