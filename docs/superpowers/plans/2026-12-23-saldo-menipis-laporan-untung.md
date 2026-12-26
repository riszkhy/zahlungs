# Saldo Menipis dan Laporan Untung Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An organization on central services is warned before its balance runs out, and the platform operator sees what central services earned.

**Architecture:** One pure rule in `ServiceWallets` decides Menipis/Habis for every page; the limit is a column of `organizations`. The report is a read-only module, `Services.CentralProfit`, a fixed number of aggregate queries over `service_transactions`, with its own LiveView.

**Tech Stack:** Phoenix 1.8, LiveView 1.2, Ecto, MariaDB. No new dependencies.

**Spec:** `docs/superpowers/specs/2026-12-23-saldo-menipis-laporan-untung-design.md`

## Global Constraints

- Habis: balance ≤ 0. Menipis: 0 < balance < limit. Nothing for an organization with `service_source` "own".
- Limit: whole rupiah, 0 to 1.000.000.000, default 100.000, also for existing organizations. Only a warning: it never refuses a sale.
- The limit is changed by an admin (role from the database) of their own organization, never one from params.
- `provider_cost` and profit are for the superadmin only (role from the database). `provider_cost` is `load_in_query: false`: aggregate it explicitly.
- The operator's process has no organization: root queries at `Transaction`, joins to store and organization, or `skip_org_id: true`.
- Dates of the report use the default zone (`LocalTime.day_range/2`).
- UI text Indonesian, MD3 components on the operator's pages and `/admin/service-balance`; Home keeps its own style. Amount fields: `AmountInput.strict/1` + `MoneyInput` with `data-strict`.
- Tests touching central tables or the wallet are `async: false` and run in one group. Made-up names only. Tests never call SBI.
- Commits: `type(saldo-menipis-laporan-untung): subject`, with the Co-Authored-By line.

## Review Focus

- A balance exactly at the limit, at 0, one rupiah either side, and a limit of 0: the tag agrees on Home, the admin's page and the operator's list.
- An organization switched back to its own account, or suspended, with a low balance: no warning, and its past central services still in the report.
- A success with no `provider_cost`: named, never counted as pure profit.
- A service that failed by the operator's decision, by each path (review, correction, mark), and an ordinary SBI failure: only the former is named as a possible loss.
- `from`/`to` in the address missing, reversed, not dates, or maps: a message, never a crash.

---

### Task 1: The limit and the rule

**Files:**
- Create: `priv/repo/migrations/20261223140000_add_low_balance_limit.exs`
- Modify: `lib/zahlungs/organizations/organization.ex`, `lib/zahlungs/service_wallets.ex`
- Test: `test/zahlungs/service_wallets_test.exs`

**Interfaces:**
- Produces:
  - `Organization.low_balance_limit` (Decimal), `Organization.low_balance_limit_changeset(organization, attrs)`
  - `ServiceWallets.level(organization, balance) :: :empty | :low | nil` (pure; also nil for a non-active organization)
  - `ServiceWallets.warning(organization_id) :: %{level: :empty | :low | nil, balance: Decimal, limit: Decimal, central?: boolean}`
  - `ServiceWallets.set_low_limit(admin, amount) :: {:ok, organization} | {:error, :not_admin | changeset}`; announces with `announce_change/1`
  - `list_wallets/2` rows gain `:level`; option `low_only: true` keeps tagged rows, smallest balance first
  - `ServiceWallets.count_low(operator) :: {:ok, integer}`

- [ ] **Step 1: Write the failing tests**, `describe "a low balance"`:

```elixir
test "the level, at and around the limit" do
  org = %Organization{service_source: "central", status: "active", low_balance_limit: Decimal.new(100_000)}
  level = fn org, n -> ServiceWallets.level(org, Decimal.new(n)) end
  assert level.(org, 100_000) == nil
  assert level.(org, 99_999) == :low
  assert level.(org, 1) == :low
  assert level.(org, 0) == :empty
  assert level.(org, -5_000) == :empty
  zero = %{org | low_balance_limit: Decimal.new(0)}
  assert level.(zero, 1) == nil
  assert level.(zero, 0) == :empty
  assert level.(%{org | service_source: "own"}, 0) == nil
  assert level.(%{org | status: "suspended"}, 0) == nil
end
```

  - "an organization starts at 100.000": `warning(org.id).limit` equals 100000.
  - "an admin sets their own organization's limit, no other's": set "250000"; the other organization's stays 100000; `{:service_wallet_changed, id}` is received; a sale is still accepted below the limit (`warning` changes, `balance` doesn't).
  - "refuses a cashier, and amounts that are no limit": cashier and an admin demoted since → `:not_admin`; "-1", "10.5", "1000000001", "", "abc" → changeset errors on `:low_balance_limit`; "0" and "1000000000" pass.
  - "the operator's list tags, filters and counts": four organizations (low, empty, enough, own account at 0): `level` per row; `low_only: true` gives [empty, low]; with `search:` too; `count_low` = count before + 2 regardless of search; a cashier/admin gets `:not_platform_admin`.

- [ ] **Step 2:** `mix test test/zahlungs/service_wallets_test.exs` — Expected: the new tests FAIL (undefined `level/2`, missing field).
- [ ] **Step 3: Implement.** Migration: `add :low_balance_limit, :decimal, precision: 15, scale: 2, null: false, default: 100_000` (reversible `change`). Changeset: cast, required, 0..1_000_000_000, whole (message "isi rupiah bulat"). `low_only`/`count_low` filter in SQL with the same conditions as `level/2`.
- [ ] **Step 4:** run again — Expected: 0 failures. `mix ecto.rollback --step 1` then `mix ecto.migrate` with `MIX_ENV=test` — Expected: both succeed.
- [ ] **Step 5: Commit** `feat(saldo-menipis-laporan-untung): a low balance limit per organization`

### Task 2: The warning on the screens

**Files:**
- Modify: `lib/zahlungs/home.ex`, `lib/zahlungs_web/live/home_live.ex`, `lib/zahlungs_web/live/service_wallet_live.ex`, `lib/zahlungs_web/live/platform_live/balances.ex`, `lib/zahlungs/topup_requests.ex` (only if no pending count exists: `pending?(organization_id) :: boolean`)
- Create: `lib/zahlungs_web/components/wallet_level.ex`
- Test: `test/zahlungs/home_test.exs`, `test/zahlungs_web/live/home_live_test.exs`, `service_wallet_live_test.exs`, `platform_live/balances_test.exs`

**Interfaces:**
- Consumes: Task 1's `warning/1`, `set_low_limit/2`, `list_wallets/2`, `count_low/1`.
- Produces: `ZahlungsWeb.WalletLevel.badge/1` (attr `level`; "Menipis" tone warning, "Habis" tone error, nothing for nil); `WalletLevel.text(level, balance)` = "Saldo layanan menipis: Rp 80.000" / "Saldo layanan habis: −Rp 5.000". `admin_overview/2` gains `:wallet`, the `warning/1` map.

- [ ] **Step 1: Write the failing tests**
  - Home: low → text and a link to `/admin/service-balance`, in one store and in all stores; the "nothing to do" state isn't shown with it; enough balance, or own account → no text; a cashier's home → no text and no balance.
  - Saldo layanan: the warning and "Ingatkan bila di bawah Rp 100.000"; `open_limit`, `save_limit` with `%{"limit" => "250.000"}` updates the line and closes the popup; "1.500.000.00" keeps the popup, what was typed and an error; `save_limit` with no popup open changes nothing; a waiting request adds "Pengajuan isi saldo sedang diperiksa."; `{:service_wallet_changed, id}` brings the warning; own account → neither warning nor line.
  - Saldo usaha (operator): badges; chip "Perlu diisi (N)", event `toggle_low` filters together with the search; empty result "Tidak ada usaha yang perlu diisi."; an organization's page shows the badge and limit and no way to change it.
- [ ] **Step 2:** run the four files — Expected: new tests FAIL on missing text/events.
- [ ] **Step 3: Implement.** Home: the row goes in the existing list of things to do, first. The popup is `md_dialog`, state one assign `limiting` (nil or `%{value, error}`).
- [ ] **Step 4:** run again — Expected: 0 failures.
- [ ] **Step 5: Commit** `feat(saldo-menipis-laporan-untung): warn of a low balance`

### Task 3: The profit report's figures

**Files:**
- Create: `lib/zahlungs/services/central_profit.ex`
- Test: `test/zahlungs/services_central_profit_test.exs` (async: false)

**Interfaces:**
- Produces: `CentralProfit.report(operator, from, to) :: {:ok, report} | {:error, :not_platform_admin | :invalid_range}`; report:

```elixir
%{count: 0, price: Decimal, cost: Decimal, profit: Decimal,   # price = harga usaha, cost = modal SBI
  by_organization: [%{id:, name:, count:, price:, cost:, profit:}],
  by_category: [%{category:, count:, price:, cost:, profit:}],
  unknown_cost: 0, decided_failures: %{count: 0, cost: Decimal}, in_review: 0}
```

- [ ] **Step 1: Write the failing tests** (services sold as in `services_central_desk_test.exs`: harga usaha 10.400, modal 10.150)
  - "sums successes per organization and category, largest profit first": two organizations, two categories; profit 250 each; totals equal the sums of both lists.
  - "a cost above harga usaha is a loss": provider_cost 10.600 → profit −200.
  - "without a cost it is only named": `unknown_cost: 1`, count and sums without it.
  - "failures by decision are named, SBI's own aren't": one per path through `CentralDesk.act` (`refund`, `correct_failed`, `mark_failed`) → count 3, cost 30.450; an SBI failure adds nothing; none of them in the sums.
  - "a correction shows at once": report, `correct_failed`, report → count one less.
  - "in review is counted, and a success in review still summed".
  - "a day is the default zone's": 23:59:59 and 00:00 local on either side of the range.
  - "what isn't central stays out; an organization that left or was suspended stays in".
  - "only the operator, and a range that is one": admin, cashier, a demoted superadmin → `:not_platform_admin`; from > to → `:invalid_range`.
- [ ] **Step 2:** run — Expected: FAIL, module undefined.
- [ ] **Step 3: Implement.** Decided failure: `status == "failed"` and (`reviewed_at`, `corrected_at` or `resolved_by_id` not nil) and `review_reason` nil. Totals are summed from `by_organization`.
- [ ] **Step 4:** run — Expected: 0 failures.
- [ ] **Step 5: Commit** `feat(saldo-menipis-laporan-untung): what central services earned`

### Task 4: The report's page, and the docs

**Files:**
- Create: `lib/zahlungs_web/live/platform_live/central_profit.ex`, `test/zahlungs_web/live/platform_live/central_profit_test.exs`
- Modify: `lib/zahlungs_web/router.ex` (`live "/services/profit", PlatformLive.CentralProfit, :index`, above `/services/:id/edit`), `lib/zahlungs_web/live/platform_live/central_services.ex` (button "Laporan untung"), `CLAUDE.md`, `docs/IA.md`, `docs/SAAS-multi-pemilik.md`, `docs/DEPLOYMENT.md`

**Interfaces:**
- Consumes: `CentralProfit.report/3`; `Services.categories/0` for labels.

- [ ] **Step 1: Write the failing tests**
  - `get/2` as admin and as cashier is redirected; as superadmin 200.
  - Opens on the first of this month to today; `?from=&to=` are used; the form's `filter` event patches the address.
  - Figures, organization and category names, and a negative profit in `text-error`.
  - The three notes with their links (`/platform/services/reconcile`, `/platform/services/transactions`), each only when its count isn't 0, also when no service succeeded.
  - "Pilih rentang tanggal yang valid." for reversed, "abc", and map params, with no figures; "Belum ada layanan berhasil pada rentang ini." when empty.
  - `/admin/service-balance` and `/services/history` of the organization hold neither "Modal SBI" nor "Untung pengelola".
- [ ] **Step 2:** run — Expected: FAIL, route missing.
- [ ] **Step 3: Implement.** Rows are a table from `sm` up and cards below it, from the same assigns. Then the docs: the new modules, column, pages and rules.
- [ ] **Step 4:** run — Expected: 0 failures.
- [ ] **Step 5: Commit** `feat(saldo-menipis-laporan-untung): the operator's profit report`

## Closing checks

- `mix format --check-formatted`; `mix credo` — Expected: no issues; `mix compile --force --warnings-as-errors` — Expected: clean.
- Full suite in 4 parallel groups (every central/wallet file in one), then `services_central_concurrency_test.exs` alone — Expected: 0 failures. A dropped connection is rerun alone and reported.
- The dev database's migration (one column with a default), then a read-only look at the changed pages, desktop and mobile, for the roles signed in: save nothing there.
