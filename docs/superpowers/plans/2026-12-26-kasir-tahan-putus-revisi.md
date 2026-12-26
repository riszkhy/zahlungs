# Kasir Tahan Putus: revision of 2026-12-26

**Goal, spec, UI copy and Review Focus:** as in `2026-10-15-kasir-tahan-putus.md` and its spec. This file says what differs because the cashier changed since October (popup before paying, held carts, table orders, menu options and notes, credit sales, transfer accounts, MD3). Where the two disagree, this one holds.

## What changed, and what it means here

| Then | Now | Consequence |
| --- | --- | --- |
| `checkout` records the sale | `review_checkout` → `confirm_checkout` | the key goes along in `checkout_payment/1`; the popup isn't restored |
| a line is a product | a line is product + options + note (`CashierLive.Cart`) | items in the copy carry option ids and the note |
| 11 events change the cart | about 20 do, all through `assign_totals/1` | `cart_saved` is pushed from `assign_totals/1`, when the copy differs from the last one pushed |
| cash, QRIS, card, transfer | plus credit; methods can be off; a transfer names an account | the copy has `transfer_account_id`, `customer_id`, `down_payment`, `due_date`; a method that is off becomes cash |
| no table orders | a cart may be a table's order, `taken` by the shift | the copy has `table_order_id`; the order is attached again only while this cashier still has it, else the cart is dropped |
| `Catalog.list_products/2` had no `ids:` | it has | nothing to add |
| the `Amount paid` field pushed its value on mount | same | it is rendered with the server's value instead, so switching method and back stays right |

## Task 1: one cart, at most one sale

As planned, with these differences:

- Migration `20261226200000_add_client_ref_to_sales.exs`.
- The key is looked up right after the shift is locked, before the table order (a paid order would answer `:table_order_unavailable` first).
- `Shifts.lock_current_shift/1` reads before it locks, so a second click that waited for the lock has an old snapshot and doesn't see the first sale. The transaction therefore runs in `Repo.retry_transaction/1`, and the unique index answers what the lookup missed.
- Extra test, really concurrent, on committed rows of its own: `test/zahlungs/sales_concurrency_test.exs`.

## Task 2: the cart's key and copy

- `CartBackup.snapshot/1` → `%{v: 1, user_id, shift_id, key, items: [[product_id, quantity, unit_price, option_ids, note]], discount, tax, amount_paid, payment_method, transfer_account_id, customer_id, down_payment, due_date, table_order_id}`. Ids and amounts only: no product or customer names, no cost.
- A recorded cart, at checkout: `show_recorded/3` (receipt, customer's balance, empty cart), shared with Task 3.

## Task 3: restoring

- `CartBackup.parse/1` also bounds ids, quantities, the number of lines and the amounts' text: a copy that crashed the screen would be sent again on every reconnect.
- `CartBackup.rebuild(items, products, groups, business_type)` → `{lines, notes}`; an option that is gone gives `Pilihan <name> berubah. Periksa lagi.` instead of a price note (the copy has no names); a menu item in a retail store is `tidak dijual lagi`.
- The field `Amount paid` is always brought in line with the server at the end of `restore_cart`.

## Task 4: the tablet side

- Locks: Complete sale, the popup's `Ya, selesaikan`, quick cash, the tiles, the quantity, remove and Ubah buttons, Tunda, Lanjutkan and Ambil.
- `docs/DEPLOYMENT.md`: a section before "Catatan saat upgrade", and the migration under it.

## Known limits (accepted)

- Tunda or Lanjutkan whose answer is lost with the connection: the copy on the tablet is the one from before. After Tunda the cart is then both on the screen and held; after Lanjutkan the held cart is gone and only what was on the screen comes back.
