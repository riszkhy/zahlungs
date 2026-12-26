# Produk layanan usaha ikut pusat Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Every organization's service products follow the platform operator's list; its admin only sets the margin and what is sold.

**Architecture:** A `service_products` row with `central_product_id` already holds only a margin and is filled from the operator's product when read (`Services.CentralCatalog`). That now also serves organizations on their own deposit accounts, whose cost is the operator's cost without the operator's margin. `Services.ProductLinks` is the one rule that ties an organization's typed product to the operator's by its code: the migration, the preview before it, and the operator's own edits all use it. No new column.

**Tech Stack:** Elixir, Phoenix LiveView, Ecto on MariaDB. No new dependency.

**Spec:** `docs/superpowers/specs/2026-12-26-produk-ikut-pusat-design.md`

## Global Constraints

- An organization's own deposit account keeps paying for its services; `source` on a transaction or inquiry stays what it means today.
- Cost: own account → the operator's `cost`; central services → harga usaha, as now. An organization on central services never sees the operator's cost, margin or what SBI charged.
- Selling price = cost + the organization's margin, rounded up by its `price_rounding`. A bill: SBI's total + the organization's fee per month; the operator's fee only on central services.
- A product without a margin is not on the cashier screen.
- No recorded transaction, inquiry, commission or report changes.
- A product the operator doesn't have keeps selling at its last price; it can only be taken off sale, put back, or deleted.
- Only an admin, by the role in the database, writes, and only in their own organization.
- "Typed" below means a row without `central_product_id` that isn't deleted.
- Texts in Indonesian, code and commits in English; MD3 components; tests use made-up names and never call SBI. Tests that write the operator's products are `async: false`.
- The dev database is migrated only after the merge: the code on `master` hides linked products from an organization on its own account.

## Review Focus

1. The operator's product is inactive when the link is made: linking it would stop a sale that works today, so it isn't linked until it is active (Task 2).
2. The same code is a bill on one side and not on the other: their margins live in different fields, so it would sell with a fee of Rp 0; not linked (Task 2).
3. Two typed products with one code, and the last one sold is off sale: the one on sale is kept (Task 2).
4. SBI's price rises, the operator refreshes, then it falls: "Modal SBI naik" goes away and stays away (Task 1).
5. A bill sold through a manual account after its fee was set on the page: that fee is charged, not Rp 0 (Task 1).

---

### Task 1: Selling the operator's products on an own account

**Files:**
- Modify: `lib/zahlungs/services/central_catalog.ex`, `lib/zahlungs/services.ex`, `lib/zahlungs/services/product.ex`, `lib/zahlungs_web/live/service_product_live/central.ex` (the renamed key only)
- Test: `test/zahlungs/services/central_catalog_test.exs`, `test/zahlungs/services_central_test.exs`, `test/zahlungs/services_review_test.exs`

**Interfaces:**
- Produces, in `CentralCatalog` (`source` is `"own"` or `"central"`):
  - `list_products(source, opts) :: [%Product{}]`, `get_sellable(id, source) :: %Product{} | nil`.
  - `offers(admin, opts) :: {:ok, [%{central_id, name, category, operator, provider_code, cost, product}]} | {:error, :not_admin}`. `cost` replaces `business_price`; nil for a bill.
  - `set_margins/3` and `set_selling/3` as now, without `:not_central`.
  - `unlinked(admin, opts) :: {:ok, [%Product{}]} | {:error, :not_admin}`: typed products by name, options `:category` and `:search` as `offers/2`; `[]` on central services.
  - `set_unlinked_selling(admin, id, selling?)` and `delete_unlinked(admin, id) :: :ok | {:error, :not_admin | :unavailable}`; the delete is soft. A linked, deleted, unknown or another organization's id → `:unavailable`.
- `Services.list_products(opts)`: on central services the linked ones; on an own account linked and typed together, by name case aside, then id. `count_products/1` counts that list; `:limit`/`:offset` cut it in memory (both go in Task 3 with the page that uses them).

- [ ] **Step 1: Failing tests** in `central_catalog_test.exs`. Replace "each source shows only its own products…" and the `:not_central` part of "only an admin…"; the rest stays.
  - *an own account's cost is the operator's, without the operator's margin*: central cost 10150, operator's margin 250, organization's margin 1600, source `own` → `cost` 10150, price 11750; `set_source` central → 10400 and 12000; back → 10150 and 11750.
  - *an own account sells linked and typed products together*: typed "Pulsa B", linked "pulsa a" and "Pulsa C" → names in the order a, B, C; `active: true` drops one taken off sale; `category:` works on the operator's category for the linked one. On central: only the linked ones.
  - *the operator's edit reaches an own account*: name, category, `provider_code` and `provider_status` changed on the operator's product → the same on `Services.list_products/1`; `active: false` → gone from it, `active: true` → back with its margin.
  - *offers on an own account show the operator's cost*: `cost` 10150 for pulsa, nil for a bill, and no key or value holding 10400 or 250.
  - *typed products are only taken off sale, put back or deleted*: `unlinked/2` lists it, filters by `search:` on name and code with `%` literal; off → not in `list_products(active: true)`, price unchanged; delete → gone from both, row still in the database with `deleted_at`; a linked id, another organization's id, `0` → `:unavailable`; a cashier, and a struct whose role in the database is `cashier` → `:not_admin`; on central `unlinked/2` is `{:ok, []}`.
  - *a bill's fee also counts when it is entered by hand*: `set_margins` with `"bill_fee" => "3000"` → `Services.price_for(product, 100_000)` on an own account gives price 103000 (Review Focus 5).
- [ ] **Step 2: Failing tests** in `services_central_test.exs` and `services_review_test.exs`.
  - Rewrite "a product of the other source isn't sold": a typed product on central → `:product_unavailable`; back on an own account both the typed and the linked one are sold with `source: "own"`, and the wallet stays at 50000.
  - *a linked bill on an own account leaves the operator's fee out*: operator's fee 500, organization's 1500, api account on the fake provider, number `530011223331` (3 months, 735000) → `inquiry_price` price 739500, cost 735000; recorded with the same price, `source: "own"`, `provider_cost` nil.
  - *the operator's new cost while the screen is open*: `"expected_price"` of the old cost → `{:error, :price_changed}`.
  - *an actual cost above the operator's marks a linked product*: central cost 10150, actual 10500 → `Services.list_products/1` gives `provider_price` 10500; actual 10150 → nil; a bill never.
  - *the mark ends with the operator's next change* (Review Focus 4): marked at 10500, operator's cost set to 10500 → nil; then to 10200 → still nil. Set `provider_checked_at` and the operator's `updated_at` explicitly, a minute apart: they are kept in whole seconds.
  - On central services `provider_price` is always nil.
- [ ] **Step 3: Run** `mix test test/zahlungs/services/central_catalog_test.exs test/zahlungs/services_central_test.exs test/zahlungs/services_review_test.exs` — Expected: the new tests FAIL (`list_products/2`, `unlinked/2` undefined; wrong costs), the untouched ones pass.
- [ ] **Step 4: Implement.**
  - `fill(link, central, source)`: cost by source; `provider_price` kept only on `"own"` when the link's `provider_checked_at` is later than the operator's product's `updated_at` and it is above that cost, else nil.
  - `inquiry_price/1` asks `source: "central"` on the inquiry instead of whether the product is linked.
  - `note_vendor_price/2` compares with the operator's cost when the product is linked and writes on the organization's row. `update_all` on MariaDB takes no left join: read the cost to compare with first.
  - `sellable_product/2`: on `"own"` the linked one, else the typed one.
  - `Product.margin_changeset/2` of a bill sets `margin_type` "amount" and `margin_value` to the fee; errors stay on `:api_extra_fee` alone.
  - The admin check returns the source of the organization it enters.
- [ ] **Step 5: Run** the same with `test/zahlungs/services_test.exs test/zahlungs/services_api_test.exs test/zahlungs_web/live/service_product_live_test.exs test/zahlungs_web/live/service_product_live/central_test.exs test/zahlungs_web/live/service_live_central_test.exs` — Expected: PASS.
- [ ] **Step 6: Commit** `feat(produk-ikut-pusat): own accounts sell the operator's products too`.

### Task 2: Tying typed products to the list

**Files:**
- Create: `lib/zahlungs/services/product_links.ex`, `priv/repo/migrations/20261227120000_link_service_products_to_central.exs`
- Modify: `lib/zahlungs/central_services.ex`, `lib/release.ex`, `docs/DEPLOYMENT.md`
- Test: `test/zahlungs/services/product_links_test.exs`, `test/zahlungs/central_services_test.exs`

**Interfaces:**
- Consumes: Task 1's filled products and `Services.price_for/3`.
- Produces, in `Zahlungs.Services.ProductLinks` (crosses organizations, checks nobody, never called with an organization's input):
  - `link_all() :: {:ok, %{linked: n, dropped: n}}`, for the migration.
  - `link(%CentralServices.Product{}) :: %{linked: n, dropped: n}`, inside the caller's transaction; nothing for an inactive product.
  - `unlink_all() :: {:ok, %{unlinked: n, restored: n}}`, for the rollback.
  - `preview() :: [%{organization, linked, prices: [%{name, code, from, to}], categories: [%{name, code, from, to}], checks: [%{name, code}], blocked: [%{name, code}], dropped: [%{name, code, price}], left: n}]`, changing nothing.
  - `Release.preview_service_products/0` prints it.

**The rule:** a typed product with a code belongs to the operator's **active** product of the same code (trimmed, case aside) when both are bills or neither is. Per organization and operator's product one row is kept: one already linked, else one on sale, else the last sold (highest transaction id), else the highest id. The kept row gets `central_product_id` and nothing else changes on it; the others are soft-deleted with one fixed `deleted_at` that no person's delete has, so that the rollback finds them.

- [ ] **Step 1: Failing tests** in `product_links_test.exs` (`async: false`), typed products made with `service_product_fixture/1`.
  - *links by code and touches nothing else*: codes `"t10 "` and `"T10"` match; the row keeps id, margin, rounding, `active`, and its own `name`, `cost`, `provider_code` columns; `link_all/0` again → `%{linked: 0, dropped: 0}`.
  - *leaves alone*: no code, no twin, an inactive twin (Review Focus 1), bill against pulsa (Review Focus 2), an already deleted product.
  - *each organization its own link*: two organizations with one code → two links; neither sees the other's.
  - *one of two with the same code*: the last sold of two on sale is kept, the older one gone from `list_products/1`, its transaction still in `list_transactions/2`; with the last sold off sale the other is kept (Review Focus 3); never sold → the newer.
  - *what is sold before is sold the same after*, on an own api account with the fake provider, a cashier with 10% commission, operator's costs equal: pulsa 10150 + 1850 → 12000; paket data 20150 + 5% rounded to 500 → 21500; token PLN without owner check 20100 + 1400 → 21500; a bill to `530011223341` → 248000 and to `530011223331` (3 months) → 744000 with a fee of 3000. Price, cost, `commission_percent` and `Services.commission/1` are equal before and after `link_all/0`.
  - *a bill checked before and paid after*: `inquire`, `link_all/0`, `record` → the price of the check.
  - *a cost that differs*: operator's 10250 → 12100 after, and `preview/0` before said `from` 12000 `to` 12100.
  - *preview tells the rest and changes nothing*: another category, another `owner_check` or `ask_months` (`checks`), an operator's status that isn't normal (`blocked`), the dropped twin with its price, and `left` for those without a twin; the rows are the same afterwards.
  - *rollback*: `link_all/0` then `unlink_all/0` → every row as before, the dropped ones back, one a person deleted still deleted, and a row priced from the operator's list (no code of its own) still linked.
  - *the command prints it*: `capture_io(&Release.preview_service_products/0)` holds the organization's name, "Rp 12.000 → Rp 12.100", and for nothing to do "Tidak ada produk yang disambungkan."
- [ ] **Step 2: Failing tests** in `central_services_test.exs`.
  - Creating a product, changing its code, turning it on, and `copy/4` each link typed products of that code in every organization, margins kept; a refused save links nothing.
  - "takes the products with the operator's margins": after the copy the organization's products are linked, with the prices they had; `copyable/2` then has none left and `already: 0`.
- [ ] **Step 3: Run** both files — Expected: FAIL, `ProductLinks` undefined.
- [ ] **Step 4: Implement.** What writes (`link_all/0`, `link/1`, `unlink_all/0`) reads tables, not schemas (`from p in "service_products"`, named columns only, `skip_org_id: true`), because the migration runs it on databases older than the schema of that day; the moduledoc says so. `link_all/0`, `unlink_all/0` and the operator's `create_product/2`, `update_product/3`, `copy/4` run in `Repo.retry_transaction/1`. The migration's `up` and `down` only call the module. The command starts the repo with `Ecto.Migrator.with_repo/2`, like `Release.seed/0`.
- [ ] **Step 5: Run** both files with `test/zahlungs/services_central_test.exs` — Expected: PASS. On the test database migrate, roll back one step, migrate — Expected: all succeed.
- [ ] **Step 6: `docs/DEPLOYMENT.md` §9**, an entry with these steps in order: the operator presses Perbarui harga; `git pull`, `mix deps.get --only prod`, `mix compile`; `mix run --no-start -e "Release.preview_service_products()"` (all with `MIX_ENV=prod` and the usual variables) **before** `./build.sh`, which migrates by itself; the owner reads the list; then build, migrate and restart at once, outside busy hours: between the migration and the restart the old version shows no products on Layanan. A server whose central list is empty links nothing: products stay as they are until the operator fills the list (Salin dari usaha).
- [ ] **Step 7: Commit** `feat(produk-ikut-pusat): typed products follow the operator's by their code`.

### Task 3: One page, and the typed form gone

**Files:**
- Modify: `lib/zahlungs_web/live/service_product_live/index.ex` (replaced by today's `central.ex`, module `ServiceProductLive.Index`), `lib/zahlungs_web/router.ex`, `lib/zahlungs_web/controllers/service_product_export_controller.ex`, `lib/zahlungs_web/live/service_live/index.ex`, `lib/zahlungs_web/live/platform_live/central_services.ex`, `lib/zahlungs_web/live/platform_live/central_copy.ex`, `lib/zahlungs/services.ex`, `lib/zahlungs/services/product.ex`, `test/support/fixtures/services_fixtures.ex`
- Delete: `lib/zahlungs_web/live/service_product_live/central.ex`
- Docs: `CLAUDE.md`, `docs/IA.md`, `docs/SAAS-multi-pemilik.md`
- Test: `test/zahlungs_web/live/service_product_live_test.exs` (replaced by today's `service_product_live/central_test.exs`), `service_product_export_controller_test.exs`, `service_live_central_test.exs`, `service_live_test.exs`, `service_commission_live_test.exs`, `services_test.exs`, `services_catalog_test.exs`, `services_api_test.exs`, `services_review_test.exs`, `central_services_test.exs`

**Interfaces:**
- Consumes: everything Task 1 produces.
- Routes: `/admin/services` → `ServiceProductLive.Index, :index`; `/admin/services/central` → the same view with action `:moved`, which goes to `/admin/services`; `/admin/services/new` and `/:id/edit` are gone.
- Removed from `Services`: `create_product/1`, `update_product/2`, `change_product/2`, `delete_product/1`, `get_product!/1`, `count_products/1`, `catalog_account/0`, `search_catalog/2`, `price_update/1`, `apply_price_update/2`, and the options `:operator`, `:limit`, `:offset` of `list_products/1`; `Product.changeset/2`. `search_provider_catalog/2` stays: the operator uses it.
- Fixtures: `service_product_fixture/1` inserts by itself with the same defaults; new `change_service_product(product, attrs)` and `delete_service_product(product)` take the place of the removed functions in tests.

- [ ] **Step 1: Failing tests** in the page's test file, each on both sources where the text differs.
  - own: "Modal Rp 10.150", "Harga jual Rp 11.750", "Persen dari modal"; central: "Harga usaha Rp 10.400", as now. On an own account the HTML has no "Harga usaha", 10.400 or 250.
  - a product without a margin says "Belum diatur" and isn't on `/services`; after "Simpan" it is.
  - no "Produk baru", "Cari di daftar SBI", "Perbarui dari SBI" or `/edit` link.
  - "Modal SBI naik" when `provider_price` is there; never on central.
  - "Belum ada di daftar pusat": a typed product with its price, "Berhenti jual" ↔ "Jual lagi", "Hapus" with `data-confirm`, no "Ubah untung"; the section is absent without any, follows the search and category, and says "Tetap dijual dengan harga terakhirnya. Minta pengelola Zahlungs menambahkan kodenya supaya untungnya bisa diatur lagi."
  - a bill whose fee by hand differs from its api fee, with an active manual account: "Dicatat manual: + Rp 2.500 per bulan" (or "+ 2% dari tagihan"); without a manual account no such line.
  - the operator turned the product off while the popup was open → "Produknya sudah berubah. Periksa daftarnya lagi.", nothing saved.
  - `get("/admin/services/central")` → redirected to `/admin/services`; a cashier → `/`; `get("/admin/services/new")` → 404.
- [ ] **Step 2: Failing tests** elsewhere.
  - Export on an own account: heading "Modal", the operator's cost, a linked bill's fee in "Margin", typed products too, only this organization's; `category` filters.
  - `/services` without products: "Belum ada produk Pulsa. Admin mengatur untungnya di menu Produk layanan."
  - `/platform/services`: the form says "Berlaku langsung di semua usaha. Kalau tidak aktif, produk ini berhenti dijual."; the price update says "Modal baru juga mengubah harga jual usaha yang memakai akunnya sendiri." `/platform/services/copy`: "Produk usaha dengan kode yang sama langsung mengikuti daftar pusat; untungnya tetap." in place of "Produk usaha itu tidak berubah."
- [ ] **Step 3: Run** the page, export, `service_live_central` and platform test files — Expected: the new tests FAIL.
- [ ] **Step 4: Implement** the page with `git mv -f` of `central.ex` over `index.ex`. Its words by source come from one place (cost label, intro, percent label, bill text), since both read the same markup. Then the routes, export, texts, and the removals; drop the tests of what is gone (typed form, its validations, paging, operator filter, an organization's own SBI search and price update) after checking that `central_services_test.exs` and `platform_live/central_services_test.exs` have the operator's counterpart of each, adding any that is missing.
- [ ] **Step 5: Run** every test file that mentions `service`, split in three runs — Expected: PASS. `mix compile --warnings-as-errors`, `mix format --check-formatted`, `mix credo` — Expected: clean. `grep -rn "admin/services/central\|/admin/services/new" lib` — Expected: the `:moved` route only.
- [ ] **Step 6: Docs.** `CLAUDE.md`: the PPOB "Products" bullet, "Catalog" (an organization no longer refreshes prices), "Its products" under central services, `ProductLinks` and the preview command under releases. `docs/IA.md`: the tree and the three passages on `/admin/services`. `docs/SAAS-multi-pemilik.md`: the paragraph on switching.
- [ ] **Step 7: Commit** `feat(produk-ikut-pusat): one page for every organization's service products`.

---

## After the tasks

- [ ] Whole-branch review by a fresh reviewer; its fixes.
- [ ] Full suite — Expected: 0 failures. `mix sobelow` — Expected: nothing new.
- [ ] In the browser with sample data that is never saved: `/admin/services` on both sources at desktop and phone width, the popup, the "Belum ada di daftar pusat" section, `/services`.
- [ ] `Release.preview_service_products()` on the dev database (reads only) and show the owner the list. **Stop here:** merging, pushing and migrating the dev database each wait for their yes, in that order.
