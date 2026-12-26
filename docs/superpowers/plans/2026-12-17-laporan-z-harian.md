# Laporan Z harian per toko Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An admin sees and prints (58 mm) the daily Z report of one store: every shift opened that local day, summed.

**Architecture:** `Shifts.daily_report/2` sums `Shifts.shift_report/1` over the store's shifts of the day (no new money SQL). A plain controller prints it on 58 mm like the shift slip; an admin LiveView `/reports/daily-z` lists the shifts and links to the print.

**Tech Stack:** Phoenix 1.8, LiveView 1.2, Ecto/MySQL, ExUnit + `ZahlungsWeb.LiveDriver`.

**Spec:** `docs/superpowers/specs/2026-12-17-laporan-z-harian-design.md`

## Global Constraints

- Admin only: routes in the `scope "/"` with `pipe_through [:browser, :require_authenticated_user, :require_admin_user]`; the LiveView in `live_session :require_admin_user`.
- The store is `Scope.store_id(scope)` — never a `store_id` from params. "Semua toko" (nil) → `{:error, :no_store}`; message "Pilih satu toko di atas untuk melihat laporan Z harian."
- A shift belongs to the local date of `opened_at` (`Zahlungs.LocalTime.day_range(date, date, store)`).
- Titles: "LAPORAN Z HARIAN (sementara)" + "Bukan laporan akhir" while any shift of the day is open, else "LAPORAN Z HARIAN". Open shifts named as "Belum tutup: #<id> <name>".
- Signatures "Disusun" and "Pemilik/Supervisor". Empty day text: "Belum ada shift pada tanggal ini."
- Money is `Decimal`, shown with `format_money/1`; dates `dd/mm/YYYY`.
- The shift X/Z slip (`/shifts/:id/print`) must print exactly as today; its tests stay green.
- No new dependencies. Commit format `type(laporan-z-harian): subject` + `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`.
- Tests use made-up values only.

## Review Focus

- A `?date=` that is not a date (`2026-13-40`, `abc`, empty) → the store's today, never a crash (Task 2 and 3 tests).
- A shift opened just before local midnight vs. just after (UTC dates differ from local) → belongs to its local date (Task 1 test).
- Another store's (or another organization's) shift on the same date → never included (Task 1 test).
- A cashier hitting `/reports/daily-z/print` directly → refused like other admin routes (Task 2 test).
- A day where every shift is still open → counted cash / variance shown as "—", not 0 "pas" (Task 1 + Task 2 tests).

---

### Task 1: `Shifts.daily_report/2`

**Files:**
- Modify: `lib/zahlungs/shifts.ex`
- Test: `test/zahlungs/daily_report_test.exs` (new, `async: true`)

**Interfaces:**
- Consumes: `Shifts.shift_report/1` (existing), `LocalTime.day_range/3`, `Scope.store_id/1`.
- Produces: `Shifts.daily_report(%Scope{}, %Date{}) :: {:ok, report} | {:error, :no_store}` where `report` is
  `%{store: %Store{}, date: %Date{}, shifts: [%{shift: %Shift{user: preloaded}, report: map}], open_shifts: [%Shift{}], final?: boolean, totals: map}`.
  `totals` has the summed keys `opening_cash transactions sales_total cash_total noncash_total credit_total credit_down_payment payments_cash payments_noncash cash_in cash_out service_count service_total service_cash_total expected_cash gross promo_discount manual_discount tax net`, `returns`/`voids` (`%{count, total, after_close}`), `by_method`/`transfers`/`cash_out_by_category` (`[{key, Decimal}]`, merged, non-zero, same order rules as `shift_report/1`), and `counted_cash`, `variance`, `closed_expected_cash` (sums over closed shifts; `nil` when none is closed).

- [ ] **Step 1: Write the failing tests** in `test/zahlungs/daily_report_test.exs` (helpers like `shift_report_test.exs`: `user_on_shift_fixture/0`, `Sales.create_sale/3`, `Shifts.close_shift/3`; move a shift's `opened_at` with `Ecto.Changeset.change/2 |> Repo.update!` to place it in time; admin scope `Scope.for_user(admin_fixture(), store.id)` or `store_scope(store)` as the store's tests do):
  - `"sums the shifts of the day"`: two cashiers' shifts on the same day in the default store, sales cash + transfer (with `transfer_account_fixture/0`) + a qris, one closed with counted cash. For every summed key: `totals.k == Enum.reduce(shifts, 0, &(&1.report.k + acc))`; `Map.new(totals.by_method)["cash"]` equals the sum of both; `length(shifts) == 2`.
  - `"a shift belongs to its local opening date"`: store offset 7; shift A `opened_at` = `~N[2026-12-17 16:30:00]` UTC (23:30 local on the 17th), shift B `~N[2026-12-17 17:30:00]` UTC (00:30 local on the 18th). `daily_report(scope, ~D[2026-12-17])` has A only; `~D[2026-12-18]` has B only.
  - `"leaves out other stores"`: a shift in `store_fixture()` on the same date is not in the default store's report.
  - `"open shifts make it provisional"`: one closed (counted cash 10000, variance known), one open → `final? == false`, `open_shifts` = [the open one], `totals.counted_cash` and `totals.variance` equal the closed shift's only, `closed_expected_cash` equals the closed shift's `expected_cash`.
  - `"all shifts open"`: `totals.counted_cash == nil`, `totals.variance == nil`.
  - `"empty day"`: `~D[2020-01-01]` → `shifts == []`, `final? == true`, `Decimal.equal?(totals.net, 0)`, `totals.by_method == []`.
  - `"no store"`: admin with "all stores" scope → `{:error, :no_store}`.

- [ ] **Step 2: Run** `mix test test/zahlungs/daily_report_test.exs` — Expected: FAIL, `Shifts.daily_report/2 is undefined`.

- [ ] **Step 3: Implement `daily_report/2`** in `lib/zahlungs/shifts.ex` next to `shift_report/1`, with a `@doc`. Query `Shift` where `store_id == Scope.store_id(scope)` and `opened_at` in `day_range(date, date, store)`, `order_by: [asc: :opened_at, asc: :id]`, preload `:user`; the store is the scope's. Summing: `Decimal.add` for money keys, `+` for counts; list keys merged into a map then re-ordered (`@methods`, `@cash_out_order`, transfers sorted by label) dropping zeros.

- [ ] **Step 4: Run** the test file — Expected: all pass. Also `mix test test/zahlungs/shift_report_test.exs` — still green.

- [ ] **Step 5: Commit** `feat(laporan-z-harian): sum a store's shifts of one day`.

### Task 2: Print page `/reports/daily-z/print`

**Files:**
- Create: `lib/zahlungs_web/controllers/daily_z_report_controller.ex`, `lib/zahlungs_web/controllers/daily_z_report_html.ex`, `lib/zahlungs_web/controllers/daily_z_report_html/show.html.heex`
- Modify: `lib/zahlungs_web/router.ex` (admin `scope "/"`, beside `tables/print`: `get "/reports/daily-z/print", DailyZReportController, :show`)
- Optional (builder's call, spec): shared section component used by both slips, e.g. in `shift_report_html.ex`.
- Test: `test/zahlungs_web/controllers/daily_z_report_controller_test.exs`

**Interfaces:**
- Consumes: `Shifts.daily_report/2`; `ShiftReportHTML.cash_out_label/1`, `local/2`, `variance_text/1` (reuse, don't copy).
- Produces: `DailyZReportController.show/2`; `Zahlungs.LocalTime.parse_date(String.t() | nil, store) :: Date.t()` (ISO date, else `LocalTime.today(store)`), used by Task 3 too (add a small test for it in `test/zahlungs/local_time_test.exs` or the controller test).

- [ ] **Step 1: Write the failing tests** (ConnCase, admin logged in on the default store):
  - `"prints the day's Z"`: one closed shift today → 200, body contains `"LAPORAN Z HARIAN"`, not `"(sementara)"`, contains `"Total selisih"`, `"Disusun"`, `"Pemilik/Supervisor"`, the shift's `#<id>`.
  - `"provisional while a shift is open"`: an open shift → contains `"LAPORAN Z HARIAN (sementara)"`, `"Bukan laporan akhir"`, `"Belum tutup: ##{id}"`, and (no closed shift) no `"Total selisih"`.
  - `"bad date falls back to today"`: `?date=abc` and `?date=2026-13-40` → 200 with today's date `dd/mm/YYYY` printed.
  - `"given date"`: `?date=2020-01-01` → contains `"01/01/2020"` and `"Belum ada shift pada tanggal ini."`.
  - `"cashier refused"`: cashier → redirected (as other admin routes do; assert `redirected_to(conn)` is not the print path).
  - `"no store"`: admin after `post "/stores/select", %{"store_id" => "all"}` → redirect to `/reports/daily-z` with flash `"Pilih satu toko di atas untuk melihat laporan Z harian."`.

- [ ] **Step 2: Run** `mix test test/zahlungs_web/controllers/daily_z_report_controller_test.exs` — Expected: FAIL (no route).

- [ ] **Step 3: Implement** route, controller (bare layout like `ShiftReportController`: `put_root_layout(html: false) |> put_layout(html: false)`), and template with the spec's sections 1-9, the shift slip's exact `<style>`. Per-shift line: `#id name-or-email`, `HH:MM–HH:MM` (or "masih buka"), its `variance_text`. Cashier name: `user.name || user.email`. "Kas dihitung"/"Total selisih" only when `totals.counted_cash` is not nil, beside "Kas seharusnya (shift tutup)" = `closed_expected_cash` when some shift is still open.

- [ ] **Step 4: Run** the test file, then `mix test test/zahlungs_web/controllers/shift_report_controller_test.exs` — Expected: all pass.

- [ ] **Step 5: Commit** `feat(laporan-z-harian): print the daily Z on 58 mm paper`.

### Task 3: Admin page `/reports/daily-z`, menu and docs

**Files:**
- Create: `lib/zahlungs_web/live/report_live/daily_z.ex` (`ZahlungsWeb.ReportLive.DailyZ`)
- Modify: `lib/zahlungs_web/router.ex` (`live "/reports/daily-z", ReportLive.DailyZ, :index` with the other reports), `lib/zahlungs_web/components/layouts.ex` (menu `{"Laporan Z harian", ~p"/reports/daily-z"}` after `"Laporan piutang"`), `CLAUDE.md` (extend the "Shift report X/Z" bullet: daily Z, `Shifts.daily_report/2`, routes), `docs/IA.md` (both routes, admin).
- Test: `test/zahlungs_web/live/daily_z_live_test.exs`

**Interfaces:**
- Consumes: `Shifts.daily_report/2`, the date parser from Task 2.
- Produces: the page; events `"set_date"` (`%{"date" => "YYYY-MM-DD"}`) → `push_patch` to `?date=`.

- [ ] **Step 1: Write the failing tests** (LiveDriver; `mount_live(ReportLive.DailyZ, admin, params: %{"date" => ...})`):
  - `"lists the day's shifts and totals"`: two shifts today → `html/1` contains both `#id`s, the cashiers' names, and `format_money` of `totals.net`.
  - `"date from params"`: `params: %{"date" => "2020-01-01"}` → contains `"Belum ada shift pada tanggal ini."`; `"abc"` → today's shifts shown.
  - `"print link carries the date"`: html contains `/reports/daily-z/print?date=<today ISO>`.
  - `"set_date patches"`: `event(socket, "set_date", %{"date" => "2020-01-01"})` → push_patch to `/reports/daily-z?date=2020-01-01`.
  - `"no store"`: `mount_live(..., admin, store: "all")` (or how LiveDriver spells "all stores") → contains `"Pilih satu toko di atas untuk melihat laporan Z harian."`.
  - Access: a cashier `get(conn, "/reports/daily-z")` is redirected.

- [ ] **Step 2: Run** `mix test test/zahlungs_web/live/daily_z_live_test.exs` — Expected: FAIL (module missing).

- [ ] **Step 3: Implement** the LiveView with MD3 components (`md_card`, `md_button` with `href` + `target="_blank"`, a native `<input type="date">` in a `phx-change="set_date"` form): summary card (penjualan bersih, transaksi, total selisih or "—"), the "(sementara)" note while open, table columns Shift # (link `/shifts/:id`), Kasir, Buka, Tutup / "masih buka", Kas seharusnya, Kas dihitung, Selisih, totals row. Route, menu, docs.

- [ ] **Step 4: Run** the test file, then the full suite with the dev server stopped: `mix test` — Expected: 0 failures. `mix format --check-formatted` and `mix credo` clean.

- [ ] **Step 5: Commit** `feat(laporan-z-harian): the daily Z page for admins`.
