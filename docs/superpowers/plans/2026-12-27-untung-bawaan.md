# Untung bawaan Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An organization on central services sells every active operator's product at harga usaha + one default margin set by the superadmin, until its admin sets another margin or stops the product.

**Architecture:** The default margin is one nullable amount on the operator's account row. `Services.CentralCatalog` joins the operator's active products with the organization's rows when it reads; a product without a row is a `Product` struct whose `id` is the text `"pusat-<central id>"`. A real row, flagged `default_margin`, is made at the first check, sale or stop, because services and inquiries need one to point at.

**Tech Stack:** Elixir / Phoenix LiveView, Ecto on MariaDB; no new dependency.

**Spec:** `docs/superpowers/specs/2026-12-27-untung-bawaan-design.md`

## Global Constraints

- The default margin: whole rupiah, 0 to 100.000, or not set (nil). Nil behaves as today; 0 sells at harga usaha. For a bill it is per month. No extra rounding.
- Only for `service_source == "central"`. On `"own"` nothing changes: a default row there counts as not priced.
- Every acting role comes from the database (`check_operator/1`, `enter/1`).
- The operator's cost and margin never reach an organization's screen, file or struct shown to it.
- An admin's own margin and "Berhenti jual" are never overwritten by the default.
- One migration, `20261228090000`, only adding two columns. Existing rows keep `default_margin = false`.
- UI text in Indonesian, MD3 components, exact copy as in the tasks. Code comments and commits in plain English.
- LiveViews call contexts only. LiveView tests use `ZahlungsWeb.LiveDriver`. Tests on the operator's rows are `async: false`, with made-up data only.
- The test database is shared with other sessions: tell them before a long run. Never migrate the dev database without the user's word (it holds real customer data).

## Review Focus

1. The first sale turns `"pusat-12"` into a row while the cashier's screen still holds `"pusat-12"`: the second sale must work, and a changed price must still find the product (Task 3, Task 6).
2. Two cashiers make the same first sale at once: one row, two services (Task 3).
3. The default is changed or emptied between Cek tagihan and Bayar: refused, nothing charged (Task 3).
4. A forged key: `"pusat-abc"`, `"pusat--1"`, an inactive product's, or any `"pusat-…"` from an organization on own accounts: `:product_unavailable`, no row left (Task 3).
5. "Pilih semua > Kembalikan ke bawaan" with a stopped product among them: it stays stopped (Task 2).

---

### Task 1: The default margin itself

**Files:**
- Create: `priv/repo/migrations/20261228090000_add_default_margin.exs`
- Modify: `lib/zahlungs/central_services/account.ex`, `lib/zahlungs/services/product.ex`, `lib/zahlungs/central_services.ex`
- Test: `test/zahlungs/central_services_test.exs`

**Interfaces:**
- Produces:
  - `central_service_accounts.default_margin` (`decimal`, precision 15, scale 2, null) and `Account.default_margin`
  - `service_products.default_margin` (`boolean`, default false, not null) and `Product.default_margin`
  - `Account.default_margin_changeset(account, attrs) :: Ecto.Changeset.t()`
  - `CentralServices.default_margin() :: Decimal.t() | nil` (no acting user, like `source/1`)
  - `CentralServices.set_default_margin(operator, amount :: String.t() | nil) :: {:ok, Account.t()} | {:error, :not_platform_admin | :no_account | Ecto.Changeset.t()}`; nil or `""` unsets it
  - `CentralServices.count_organizations(operator) :: {:ok, integer} | {:error, :not_platform_admin}`: active ones on central services

- [ ] **Step 1: Write the failing tests** in a new `describe "the default margin"`:

```elixir
test "is not set at first, then set, changed and unset", %{operator: operator} do
  central_account_fixture(operator)
  assert CentralServices.default_margin() == nil

  for {typed, kept} <- [{"1000", "1000"}, {"0", "0"}, {"100000", "100000"}] do
    assert {:ok, _} = CentralServices.set_default_margin(operator, typed)
    assert Decimal.equal?(CentralServices.default_margin(), kept)
  end

  assert {:ok, _} = CentralServices.set_default_margin(operator, "")
  assert CentralServices.default_margin() == nil
end

test "refuses what isn't whole rupiah from 0 to 100.000", %{operator: operator} do
  central_account_fixture(operator)
  {:ok, _} = CentralServices.set_default_margin(operator, "1000")

  for wrong <- ["-1", "100001", "10.5", "abc"] do
    assert {:error, %Ecto.Changeset{errors: [{:default_margin, _}]}} =
             CentralServices.set_default_margin(operator, wrong)
  end

  assert Decimal.equal?(CentralServices.default_margin(), 1000)
end

test "needs the operator and the operator's account", %{operator: operator} do
  assert CentralServices.set_default_margin(operator, "1000") == {:error, :no_account}
  {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
  forged = %{admin | role: "superadmin"}
  assert CentralServices.set_default_margin(forged, "1000") == {:error, :not_platform_admin}
  assert CentralServices.count_organizations(forged) == {:error, :not_platform_admin}
end

test "stays when the account is saved again", %{operator: operator} do
  central_account_fixture(operator)
  {:ok, _} = CentralServices.set_default_margin(operator, "1000")
  central_account_fixture(operator)
  assert Decimal.equal?(CentralServices.default_margin(), 1000)
end
```

Also `count_organizations/1`: compare before and after switching `default_org()` to central (`+ 1`); an inactive organization on central isn't counted. Use the file's own setup names for the operator and `clear_central_services/0`.

- [ ] **Step 2: Run them** — `mix test test/zahlungs/central_services_test.exs`. Expected: the new tests FAIL, `default_margin/0` undefined.
- [ ] **Step 3: Implement** the migration (`change/0`, two `alter table`), fields and functions. Messages: `"harus 0 sampai 100.000"`, `"harus rupiah bulat, tanpa sen"`, and for text that isn't a number `"isi jumlahnya, atau kosongkan"`. `@replaced` stays as it is.
- [ ] **Step 4: Run** the same file. Expected: PASS.
- [ ] **Step 5: Commit** — `feat(untung-bawaan): the operator's default margin`

### Task 2: What an organization is offered

**Files:**
- Modify: `lib/zahlungs/services/central_catalog.ex`
- Test: `test/zahlungs/services/central_catalog_test.exs`

**Interfaces:**
- Consumes: `CentralServices.default_margin/0`, `Product.default_margin`
- Produces:
  - `list_products/2` and `get_sellable/2` as now, plus default products on `"central"`; `get_sellable/2` takes an integer, `"12"` or `"pusat-12"`, and gives the organization's row when there is one
  - a product without a row: `%Product{id: "pusat-<central id>", central_product_id: id, default_margin: true, active: true}`, filled
  - `offers/2`: `product` is the default one instead of nil when a default is set and the source is central
  - `set_selling/3` also stops a default product without a row (it makes the row)
  - `use_default(admin, central_ids) :: {:ok, count} | {:error, :not_admin | :none_chosen | :unavailable}`; `:unavailable` when one isn't offered, no default is set, or the source is own

- [ ] **Step 1: Write the failing tests** (the file's `margins/1`, `price/1`, `names/1`, `switch/2`; pulsa is 10.400 harga usaha, a bill's fee 500 per month):

```elixir
defp default(ctx, amount), do: {:ok, _} = CentralServices.set_default_margin(ctx.operator, amount)

test "unset products sell at harga usaha and the default margin", ctx do
  central = central_product_fixture(ctx.operator)
  assert Services.list_products(active: true) == []

  for {amount, price} <- [{"0", "10400"}, {"1000", "11400"}, {"500", "10900"}] do
    default(ctx, amount)
    assert [%{id: id, default_margin: true} = product] = Services.list_products(active: true)
    assert id == "pusat-#{central.id}"
    assert same(Decimal.new(price(product)), price)
  end

  default(ctx, "")
  assert Services.list_products() == []
  assert CentralCatalog.get_sellable("pusat-#{central.id}", "central") == nil
end

test "a bill's default is per month", ctx do
  bill = central_bill_fixture(ctx.operator)
  default(ctx, "1000")
  product = CentralCatalog.get_sellable("pusat-#{bill.id}", "central")
  assert %{price: price, cost: cost} = CentralCatalog.bill_price(product, Decimal.new(100_000), 3)
  assert same(cost, "101500")
  assert same(price, "104500")
end

test "the admin's own margin doesn't follow the default until given back", ctx do
  central = central_product_fixture(ctx.operator)
  default(ctx, "1000")
  {:ok, 1} = CentralCatalog.set_margins(ctx.admin, [central.id], margins())
  default(ctx, "3000")
  assert [%{default_margin: false} = product] = Services.list_products()
  assert same(Decimal.new(price(product)), "12000")

  assert CentralCatalog.use_default(ctx.admin, [central.id]) == {:ok, 1}
  assert [product] = Services.list_products()
  assert same(Decimal.new(price(product)), "13400")
end

test "stopped stays stopped, whatever the default does", ctx do
  central = central_product_fixture(ctx.operator)
  default(ctx, "1000")
  assert CentralCatalog.set_selling(ctx.admin, central.id, false) == :ok
  default(ctx, "2000")
  assert CentralCatalog.use_default(ctx.admin, [central.id]) == {:ok, 1}
  assert Services.list_products(active: true) == []
  assert CentralCatalog.set_selling(ctx.admin, central.id, true) == :ok
  assert [_] = Services.list_products(active: true)
end

test "on own accounts the default counts for nothing", ctx do
  central = central_product_fixture(ctx.operator)
  default(ctx, "1000")
  :ok = CentralCatalog.set_selling(ctx.admin, central.id, false)
  :ok = CentralCatalog.set_selling(ctx.admin, central.id, true)
  switch(ctx, "own")
  assert Services.list_products() == []
  assert CentralCatalog.get_sellable("pusat-#{central.id}", "own") == nil
  assert {:ok, [%{product: nil}]} = CentralCatalog.offers(ctx.admin)
  assert CentralCatalog.use_default(ctx.admin, [central.id]) == {:error, :unavailable}
  switch(ctx, "central")
  assert [_] = Services.list_products(active: true)
end
```

Further cases, each its own test: `offers/2` shows the default product and `inspect(offers)` holds neither `10150` nor the operator's margin; `use_default/2` refuses a cashier and a forged role, `[]`, an inactive product, and an unset default (all or nothing); a product turned off by the operator is neither listed nor sellable; another organization's row and stop don't show here (`in_org/2`); a `category:` filter; an operator's product nobody used can still be deleted while a default is set.

- [ ] **Step 2: Run** `mix test test/zahlungs/services/central_catalog_test.exs`. Expected: new tests FAIL, old ones pass.
- [ ] **Step 3: Implement.** One private `rows(source, opts)` replaces `products_query/1`: the active operator's products (category filter), and the organization's rows read with `Product` as the root table so the Repo guard applies, joined in memory by `central_product_id`. Per pair one rule, `sold_row(link, central, source, default)`: an own-margin row → itself; otherwise with source `"central"` and a default → the default row or a new struct with the text id; otherwise nil. `fill/3` keeps its signature for `ProductLinks`; the default's amounts go in before it: `margin_type "amount"`, `margin_value` and `api_extra_fee` = the default, `price_rounding 0`. Read the default once per call. `active:` filters after the join. `save_margin/2` also replaces `default_margin` with false.
- [ ] **Step 4: Run** the file, then `mix test test/zahlungs/services test/zahlungs/services_central_test.exs test/zahlungs/central_services_test.exs`. Expected: PASS.
- [ ] **Step 5: Commit** — `feat(untung-bawaan): unset products sell at the default margin`

### Task 3: Checking and selling one

**Files:**
- Modify: `lib/zahlungs/services/central_catalog.ex`, `lib/zahlungs/services.ex` (`inquire/4`, `insert_transaction/3`, `sellable_product/2`)
- Test: `test/zahlungs/services_central_test.exs`, `test/zahlungs/services_central_concurrency_test.exs`

**Interfaces:**
- Consumes: `get_sellable/2` with a text id
- Produces: `CentralCatalog.keep(product) :: Product.t()`: a product with an integer id as it is; one with a text id gets its row (`default_margin: true`) and comes back filled with the row's id
- `Services.record/3` and `Services.inquire/4` take the text id as `product_id`

- [ ] **Step 1: Write the failing tests** in `services_central_test.exs`, `describe "a product at the default margin"`, default 1.000, wallet topped up, following the file's existing sale and bill helpers:
  - pulsa by `"pusat-<id>"`: price 11.400, cost 10.400, wallet cut 10.400, `service_product_id` an integer, exactly one `service_products` row, `default_margin: true`; a second sale with the same text id uses the same row
  - a cashier's commission of 50% is 500
  - a token PLN with owner check and a bill of 3 months: inquired and recorded with the text id; `inquiry.service_product_id` is the row's
  - the default changed between inquiry and record, with `"expected_price"` the old price: `{:error, :price_changed}`; emptied: `{:error, :product_unavailable}`; both leave the wallet and the count of services as they were
  - refused for a short balance: `{:error, :insufficient_balance}` and no row left
  - a refused check (provider's `:not_found`) leaves no row
  - `"pusat-abc"`, `"pusat--1"`, `"pusat-"`, `"pusat-1x"`, an inactive product's, and one from an organization on own accounts: `{:error, :product_unavailable}` from `record/3` and `inquire/4`

  In the concurrency file (a second operator's product, cleaned up in `clean_up/1`, the default set in the test): both cashiers sell `"pusat-<id>"` at once with balance for two → two `{:ok, _}`, one row in `service_products`, balance 0.
- [ ] **Step 2: Run** both files, one after the other. Expected: new tests FAIL with `:product_unavailable`.
- [ ] **Step 3: Implement.** `sellable_product/2` passes whole numbers and `"pusat-<digits>"` on and refuses the rest. In `insert_transaction/3` call `keep/1` right after it, inside the sale's transaction, so a refusal rolls it back. In `inquire/4` build the inquiry without the product's id and call `keep/1` after the provider's answer, just before the insert. `keep/1`: insert with `on_conflict: :nothing, conflict_target: []`, then read the row by `central_product_id` with `lock: "LOCK IN SHARE MODE"`; a row another cashier just committed raises 1020 there and `Repo.retry_transaction/1` runs the sale again. In `inquire/4` wrap `keep/1` and the insert in `Repo.retry_transaction/1`.
- [ ] **Step 4: Run** `mix test test/zahlungs/services_central_test.exs`, then the concurrency file **alone**, three times. Expected: PASS each time.
- [ ] **Step 5: Commit** — `feat(untung-bawaan): the first sale or check makes the organization's row`

### Task 4: The operator sets it

**Files:**
- Modify: `lib/zahlungs_web/live/platform_live/central_services.ex`, `lib/zahlungs_web/live/platform_live/balances.ex` (switch popup)
- Test: `test/zahlungs_web/live/platform_live/central_services_test.exs`, `balances_test.exs`

**Interfaces:**
- Consumes: Task 1's functions
- Events: `open_default`, `review_default` (`%{"default" => %{"amount" => _}}`), `save_default`, `cancel_default`. Assigns: `default_margin`, `default_popup` (nil or `%{step: :form | :review, typed:, amount:, error:, organizations:}`)

Copy:

- Line (only with an account): `Untung bawaan usaha: Rp 1.000` or `Untung bawaan usaha: belum diisi`, button `Ubah`; under it `Untuk produk yang belum diatur admin usaha. Tagihan: per bulan.`
- Form: title `Untung bawaan usaha`, field `Untung per layanan (Rp)`, support `Kosongkan supaya produk yang belum diatur tidak dijual.`, buttons `Batal`, `Lanjut`. The field uses `MoneyInput` with `data-strict` and is read by `AmountInput.strict/1`; blank means unset.
- Review: `Dari Rp 1.000 menjadi Rp 2.000.` (an unset side reads `belum diisi`); `Berlaku untuk N usaha di layanan pusat, pada produk yang belum diatur adminnya.`; at 0 also `Dijual persis seharga harga usaha: untung usaha Rp 0.`; when unsetting `Produk yang belum diatur berhenti dijual di N usaha.`; buttons `Batal` (first, so the popup focuses it) and `Simpan`.
- Switch popup: `Adminnya perlu mengatur harga jual dulu.` becomes, with a default, `Produknya langsung dijual dengan untung bawaan Rp 1.000; adminnya bisa mengubahnya.`; without one the old sentence stays.

- [ ] **Step 1: Write the failing tests:** without an account there is no line; typed `1.000` → review shows both amounts and the count, nothing saved yet → `save_default` saves and the line shows it; `save_default` without an open review does nothing; `1.500.000,00`, `100.001` and `abc` stay typed in the form with an error; blank unsets with its own warning; 0 has its warning; the switch popup with and without a default.
- [ ] **Step 2: Run** both files. Expected: new tests FAIL.
- [ ] **Step 3: Implement.** The review keeps the amount in the assign, so `save_default` takes nothing from the browser.
- [ ] **Step 4: Run** both files. Expected: PASS.
- [ ] **Step 5: Commit** — `feat(untung-bawaan): the operator sets it on Layanan pusat`

### Task 5: The organization's admin sees and overrides it

**Files:**
- Modify: `lib/zahlungs_web/live/service_product_live/index.ex`, `lib/zahlungs_web/controllers/service_product_export_controller.ex`
- Test: `test/zahlungs_web/live/service_product_live_test.exs`, `test/zahlungs_web/controllers/service_product_export_controller_test.exs`

**Interfaces:**
- Consumes: `offers/2` (default products), `use_default/2`, `CentralServices.default_margin/0`
- Event: `use_default` (the ticked products)

Copy:

- Intro on central with a default: `Harga usaha dipotong dari saldo setiap kali layanan dijual. Produk yang belum Anda atur dijual dengan untung bawaan Rp 1.000 dari pengelola Zahlungs. Anda bisa mengubahnya kapan saja.` Otherwise as now.
- Margin line: `· Untung Rp 1.000 (bawaan)`; a bill: `Harga usaha + Rp 1.000 per bulan (bawaan)`.
- Button `Kembalikan ke bawaan (N)` beside `Atur untung (N)`, only on central with a default; flash `N produk mengikuti untung bawaan.`
- Export: `Jenis margin` reads `Rupiah (bawaan)`.

- [ ] **Step 1: Write the failing tests:** the page with a default of 1.000 shows price, tag and intro for an unset pulsa and bill, and `Ubah untung` whose popup starts at `1.000`; saving it unchanged makes it the admin's own (tag gone, stays when the default changes); `Berhenti jual` and `Jual lagi` on an unset product; ticking two and `use_default`; no button on own accounts or without a default; the export's rows; neither page nor export holds the operator's cost or margin (extend the existing test with a default set).
- [ ] **Step 2: Run** both files. Expected: new tests FAIL.
- [ ] **Step 3: Implement.** Reread the default in `load/1`.
- [ ] **Step 4: Run** both files. Expected: PASS.
- [ ] **Step 5: Commit** — `feat(untung-bawaan): the admin sees the default and can go back to it`

### Task 6: The cashier's screen

**Files:**
- Modify: `lib/zahlungs_web/live/service_live/index.ex`
- Test: `test/zahlungs_web/live/service_live_central_test.exs`

**Interfaces:**
- Produces: private `same_product?(a, b)`: the same id, or the same `central_product_id` when both have one; used by the tiles' selected mark and both `price_changed/2` clauses instead of comparing ids

- [ ] **Step 1: Write the failing tests** (default 1.000; the setup's "Pulsa Tanpa Margin" is the unset one):
  - its tile is there; select by its text id, review, confirm: recorded at 11.400
  - select and sell it again on the same screen: a second service, still one row
  - after the first sale the default becomes 2.000: the next confirm is refused with `Harga Pulsa Tanpa Margin berubah menjadi Rp 12.400`, and the product stays selected
  - an unset bill: check, then pay
  - the default emptied while the popup is open: refused, nothing recorded
  - the existing "operator's cost and SBI's words are nowhere" test with a default set
- [ ] **Step 2: Run** `mix test test/zahlungs_web/live/service_live_central_test.exs`. Expected: new tests FAIL.
- [ ] **Step 3: Implement** `same_product?/2`. Empty list text on central without a default stays as it is; with one: `Belum ada produk <kategori> dari pengelola Zahlungs, atau adminnya menghentikan semuanya.`
- [ ] **Step 4: Run** that file and `service_live_test.exs`. Expected: PASS.
- [ ] **Step 5: Commit** — `feat(untung-bawaan): the cashier sells unset products`

### Task 7: Docs and the whole check

**Files:**
- Modify: `CLAUDE.md` ("Every organization sells the operator's products": the default margin, the text id, `keep/1`, own accounts unaffected), `docs/IA.md` (Layanan pusat, Produk layanan), `docs/DEPLOYMENT.md` section 11

- [ ] **Step 1:** Upgrade note for migration `20261228090000`: migrate **before** the restart; nothing changes for an organization until the superadmin fills Untung bawaan usaha; Kembalikan ke bawaan for one that set every margin itself. `Release.preview_service_products()` of this version needs its two columns: a server that hasn't had migration `20261227120000` yet upgrades to commit `9685070` first.
- [ ] **Step 2:** `mix format --check-formatted`, `mix compile --warnings-as-errors --force`, `mix credo`. Expected: clean.
- [ ] **Step 3:** Tell the other sessions, then the full suite: every file matching `central|provider_balance|ServiceWallet|superadmin_fixture|mfa_fixture|brand_prefixes` in one process, the rest split over two others at the same time, then each `*concurrency_test.exs` alone. Expected: 0 failures.
- [ ] **Step 4:** `mix ecto.rollback --step 1` and `mix ecto.migrate` on the **test** database. Expected: both succeed.
- [ ] **Step 5: Commit** — `docs(untung-bawaan): how it works and how to upgrade`

After the final review, a look in the browser needs the dev database migrated and an organization on central services there: ask the user first.
