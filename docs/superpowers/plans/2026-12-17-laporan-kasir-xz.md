# Laporan kasir X/Z per shift Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A printable 58 mm X (open shift) / Z (closed shift) report per shift, with the breakdowns a drawer handover needs.

**Architecture:** One read function `Shifts.shift_report/1` builds on `shift_summary/1`; a plain controller renders it at `/shifts/:id/print` in receipt style; buttons on `/cashier` and `/shifts/:id` open it in a new tab.

**Tech Stack:** Phoenix 1.8 / LiveView 1.2, Ecto + MySQL. No new dependencies.

**Spec:** `docs/superpowers/specs/2026-12-17-laporan-kasir-xz-design.md`

## Global Constraints

- Counted sales = `status == "completed" or adjusted_after_shift_close` (the rule of `shift_summary/1`); `expected_cash` of the report equals `shift_summary/1`'s.
- A sale's `subtotal` is already net of promotions (`line_total` = normal price − promo); gross = subtotal + promo discount.
- Statuses: sales `completed`, `returned`, `void`; shifts `open`, `closed`.
- Access: the shift's own cashier or an admin; another store's shift → 404 (`Shifts.get_shift!/2`); another cashier's → 404.
- Titles (verbatim): "LAPORAN X (sementara)", "LAPORAN Z (tutup shift)", X note "Bukan laporan akhir". Buttons: "Cetak laporan X", "Cetak laporan Z", "Cetak". Movement labels: `cash_drop` Setor brankas, `expense` Pengeluaran, `consignment_payment` Bayar konsinyasi, `refund` Refund, `deposit_topup` Top-up deposit, `customer_refund` Kembalian lebih bayar. Variance: "lebih" / "kurang".
- 58 mm paper: `@page { size: 58mm auto; margin: 0 }`, content ≈ 48 mm, monospace.
- Times via `Zahlungs.LocalTime` with the shift's store. Made-up test values only.

## Review Focus

- A sale returned *after* its shift closed is in the sales totals and in "Retur": the slip must say so, not double-count the cash.
- A shift with no sales at all: every section shows 0 / is left out, no crash.
- A transfer to an account later renamed: the slip lists the copied `transfer_to` labels (from `transfer_totals/1`).
- A cashier opening another cashier's shift report by id: 404, not the report.
- Printing X twice during a shift changes nothing (read only).

---

### Task 1: `Shifts.shift_report/1`

**Files:** Modify `lib/zahlungs/shifts.ex`. Test `test/zahlungs/shift_report_test.exs`.

**Interfaces:**
- Produces: `Shifts.shift_report(%Shift{}) :: map` = everything `shift_summary/1` returns, plus
  `gross`, `promo_discount`, `manual_discount`, `tax`, `net` (Decimals; `net == sales_total`),
  `by_method :: [{method, Decimal}]` in the order cash, qris, card, transfer, credit, non-zero only,
  `transfers :: transfer_totals/1`,
  `returns :: %{count, total, after_close}` and `voids :: %{count, total}` (all sales of the shift with that status; `after_close` = how many returned ones are `adjusted_after_shift_close`),
  `cash_out_by_category :: [{category, Decimal}]` (out movements, non-zero, in the order of the constraint list).

- [ ] **Step 1: Failing tests** in `test/zahlungs/shift_report_test.exs` (a cashier on shift, products at made-up prices):
  - `"breaks the sales down by method and money"`: sales cash 10000, qris 5000, card 7000, transfer 3000 (transfer account fixture), one with manual discount 1000 and tax 500, one product with a 10% promotion → `by_method` has those four totals; `manual_discount`, `tax`, `promo_discount` match; `gross == net + promo_discount + manual_discount - tax`.
  - `"expected cash equals the shift summary"`: with a cash-in, a cash drop and an expense → `report.expected_cash == shift_summary(shift).expected_cash`; `cash_out_by_category == [{"cash_drop", _}, {"expense", _}]`.
  - `"returns and voids are counted, a return after close is flagged"`: return one sale during the shift, void one, close the shift, return a third → `returns.count == 2`, `returns.after_close == 1`, `voids.count == 1`.
  - `"an empty shift reports zeros"`: no sales → `transactions == 0`, `by_method == []`, `returns.count == 0`.
- [ ] **Step 2:** Run `mix test test/zahlungs/shift_report_test.exs` → FAIL (undefined).
- [ ] **Step 3:** Implement with grouped aggregate queries over `counted_sales/1` (and over all sales of the shift for returns/voids), reusing `shift_summary/1`, `transfer_totals/1`.
- [ ] **Step 4:** Run → PASS. Commit `feat(laporan-kasir): the shift report's figures`.

### Task 2: Print page `/shifts/:id/print`

**Files:** Create `lib/zahlungs_web/controllers/shift_report_controller.ex`, `shift_report_html.ex`, `shift_report_html/show.html.heex`. Modify `lib/zahlungs_web/router.ex` (authenticated, non-live scope). Test `test/zahlungs_web/controllers/shift_report_controller_test.exs`.

**Interfaces:** Consumes `Shifts.shift_report/1`, `Shifts.get_shift!/2`. No root/app layout (like `ReceiptController`).

- [ ] **Step 1: Failing tests:**
  - open shift → 200, `=~ "LAPORAN X (sementara)"`, `=~ "Bukan laporan akhir"`, `=~ "58mm"`, no "Kas dihitung".
  - closed shift with counted cash 1000 below expected → `=~ "LAPORAN Z (tutup shift)"`, `=~ "Kas dihitung"`, `=~ "kurang"`.
  - sections: store name, "QRIS", the transfer label, "Setor brankas", "Kasir" and "Supervisor" signature lines.
  - a return after close shows "sesudah tutup".
  - another cashier's shift → 404; not logged in → redirect to log in; an admin may open any shift of their store.
- [ ] **Step 2:** Run → FAIL. **Step 3:** Implement (rows "label … amount" with `format_money/1`; sections left out when empty; "Cetak" button with `window.print()` hidden in print). Access: `get_shift!(scope, id)` (another store raises → 404), then own shift or admin, else `conn |> put_status(404) |> text("Not found")`.
- [ ] **Step 4:** Run → PASS. Commit `feat(laporan-kasir): print the X/Z report on 58 mm paper`.

### Task 3: Buttons and docs

**Files:** Modify `lib/zahlungs_web/live/cashier_live.ex`, `lib/zahlungs_web/live/shift_live/index.ex`, `CLAUDE.md`, `docs/IA.md`. Tests in `test/zahlungs_web/live/cashier_live_test.exs`, `test/zahlungs_web/live/shift_live_test.exs`.

**Interfaces:** cashier assign `closed_shift_id` (set on a successful `close_shift`, cleared on `open_shift`).

- [ ] **Step 1: Failing tests:** the close popup (`toggle_close`) html has "Cetak laporan X" linking `/shifts/<id>/print`; after `close_shift` the html has "Cetak laporan Z" linking the closed shift's print page; the shift detail shows "Cetak laporan X" for an open and "Cetak laporan Z" for a closed shift.
- [ ] **Step 2:** Run → FAIL. **Step 3:** Implement (links `target="_blank" rel="noopener"`, MD3 `md_button` on `/cashier`). Docs: CLAUDE.md bullet under Multi-store/shifts ("Shift report X/Z"), IA route line.
- [ ] **Step 4:** Run → PASS. Commit `feat(laporan-kasir): buttons to print the X and Z reports`.

## Final checks

- Stop the dev server; `mix test` → 0 failures; `mix credo` → no issues; `mix format --check-formatted`.
