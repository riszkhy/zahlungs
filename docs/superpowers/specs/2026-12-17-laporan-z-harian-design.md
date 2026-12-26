# Laporan Z harian per toko — design

Status: approved in conversation (2026-12-17). Follows the shift X/Z report
(`2026-12-17-laporan-kasir-xz-design.md`).

## Why

The shift Z report closes one cashier's drawer. The owner still has to add up
every slip of the day by hand to know what one store did that day and how much
the drawers were off in total. The daily Z report does that sum for one store
and one date, on screen and on the same 58 mm thermal paper.

## Goals

- An admin picks a store and a date and sees every shift of that day, with
  each shift's expected cash, counted cash and variance, and the day's totals.
- A printable 58 mm slip with the same sections as the shift Z, summed over
  the day's shifts, plus the list of shifts and their variances.
- The day's figures are exactly the sum of the shift slips of that day.

## Non-goals

- Several stores in one report ("semua toko").
- A date range (the sales report covers ranges).
- Storing the daily report: it is always computed when opened.
- Cashiers: they keep the X/Z slip of their own shift.

## Decisions

1. **A shift belongs to the local date it was opened on** (`opened_at` in the
   store's time zone, `Zahlungs.LocalTime.day_range/3`). A night shift opened
   on 17 Dec at 22:00 and closed on 18 Dec at 02:00 is wholly in 17 Dec's
   report. Nothing is cut at midnight; a closed shift's figures stay final.
2. **Open shifts are allowed.** While any shift of that date is still open the
   title is "LAPORAN Z HARIAN (sementara)" with "Bukan laporan akhir" and the
   open shifts are named ("Belum tutup: #12 Budi"). Once all are closed the
   title is "LAPORAN Z HARIAN". An open shift contributes its current figures
   (like its X slip) and no counted cash or variance.
3. **Admin only.** Both the page and the print route are in the admin scope
   (plug `require_admin_user` and `on_mount :ensure_admin`).
4. **The store is the navbar's choice** (`Scope.store_id/1`). With "semua
   toko" the page says "Pilih satu toko di atas untuk melihat laporan Z
   harian." and the print route redirects to the page with that flash. The
   store id never comes from params.
5. **Figures come from `Shifts.shift_report/1`** per shift, summed. No new
   SQL for the money, so the rules (counted sales, returns after close,
   refunds, services, repayments) are written once.

## How it is built

### Context: `Shifts.daily_report(scope, date)`

`daily_report(%Scope{}, %Date{}) :: {:ok, map} | {:error, :no_store}`

- `{:error, :no_store}` when `Scope.store_id(scope)` is nil.
- Shifts of the scope's store whose `opened_at` is in the local day, ordered
  by `opened_at`, preloaded `:user`.
- Returns `%{store, date, shifts: [%{shift, report}], open_shifts: [shift],
  final?: boolean, totals: map}`.
- `totals` has every money/count key of `shift_report/1` summed:
  `opening_cash, transactions, sales_total, cash_total, noncash_total,
  credit_total, credit_down_payment, payments_cash, payments_noncash, cash_in,
  cash_out, service_count, service_total, service_cash_total, expected_cash,
  gross, promo_discount, manual_discount, tax, net`;
  `returns` / `voids` as `%{count, total, after_close}` summed;
  `by_method`, `transfers`, `cash_out_by_category` merged by key (amounts
  added), keeping the shift report's order (method and cash-out order fixed,
  transfers sorted by account label), zero entries dropped.
- Plus `counted_cash` and `variance`: sums over the **closed** shifts only
  (nil when none is closed), and `closed_expected_cash`, the expected cash of
  those closed shifts, so the slip can show "kas seharusnya (shift tutup)"
  against "kas dihitung" without mixing in an open drawer.
- A day with no shift: `shifts: []`, `final?: true`, totals all zero.

### Page `/reports/daily-z` (`ReportLive.DailyZ`, admin)

- Date picker (`?date=YYYY-MM-DD`, `handle_params`); missing or invalid →
  the store's today. A future date simply shows no shift.
- Table: Shift #, Kasir (name, else email), Buka, Tutup (or "masih buka"),
  Kas seharusnya, Kas dihitung, Selisih — then a totals row. Each shift id
  links to `/shifts/:id`.
- A summary card with net sales, transactions and the total variance.
- Button "Cetak laporan Z harian" → `/reports/daily-z/print?date=…`
  (new tab). Disabled-looking text "Belum ada shift pada tanggal ini." when
  empty.
- Menu entry "Laporan Z harian" in the admin menu list (`layouts.ex`), next to
  the other reports. MD3 components, like the newer screens.

### Print `/reports/daily-z/print?date=…` (`DailyZReportController`)

Same 58 mm stylesheet and layout as `shift_report_html/show.html.heex`
(bare page, "Cetak" button hidden when printing). Sections, top to bottom:

1. Store name, address only when present, title per decision 2, date
   ("Tanggal 17/12/2026"), number of shifts, "Dicetak" time.
2. Penjualan (transaksi, kotor, promo, diskon, pajak, bersih).
3. Per metode bayar (+ uang muka tunai under credit).
4. Transfer per rekening.
5. Retur / void with the "sesudah tutup shift" note.
6. Pelunasan piutang, Layanan.
7. Kas: modal awal (all shifts), the plus lines, cash-out per category,
   **Kas seharusnya** (all shifts); then, for closed shifts, Kas dihitung and
   **Total selisih** (`variance_text/1`).
8. Per shift: `#id nama` then `buka–tutup` and its selisih (or "masih buka").
9. Signatures "Disusun" and "Pemilik/Supervisor".

The section markup that the shift slip and the daily slip share may be moved
into a function component used by both; that is the builder's call, as long
as the shift slip prints the same as today.

## Tests

- Context: two shifts on the same date (one with cash sale, a transfer, a
  promo, a return after close, a cash-out) → each total equals the sum of the
  two `shift_report/1`s; a shift opened at 23:30 local belongs to that date,
  one opened at 00:30 the next day does not; another store's shift is not
  included; open shift → `final?` false, counted/variance only from closed;
  empty day; "semua toko" → `{:error, :no_store}`.
- Print controller: admin gets 200 with "LAPORAN Z HARIAN", "(sementara)"
  while a shift is open; cashier gets the admin redirect; no store → redirect
  with flash; bad date → today.
- LiveView (LiveDriver): lists shifts and totals for the date, changing the
  date reloads, the print link carries the date, no-store message.

## Left to the builder

- Exact component split between shift and daily slips.
- Wording of small labels not fixed above.
