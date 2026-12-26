# Pengingat penyiapan meja — design

Status: approved 2026-12-19. Branch `feat/pengingat-meja`.

## Why

A coffee store starts with `table_count` 0: no QR codes, so table orders can
never come in. An admin who doesn't know the feature exists never finds it.
Home should point it out once, without nagging a takeaway-only store forever.

## What the admin sees

A card "Siapkan pesan meja" on an admin's Home, right after "Perlu tindakan"
(not inside it: it is a suggestion, not something waiting):

```
┌ Siapkan pesan meja ──────────────────────────┐
│ Kedai Utama belum punya meja. Pelanggan      │
│ bisa memesan sendiri lewat QR di meja.       │
│ [Atur meja & QR]   [Tidak pakai pesan meja]  │
└──────────────────────────────────────────────┘
```

- One row per store that needs it: active, effective type coffee,
  `table_count` 0, not skipped. One store chosen → that store only; "Semua
  toko" → every such store of the organization, one row each with its own two
  buttons (builder's call: lets a takeaway store be skipped from "Semua toko"
  too, instead of one line of names and a link to the Toko page).
- "Atur meja & QR" → `/admin/stores/:id/tables`.
- "Tidak pakai pesan meja" → the store's `table_setup_skipped` becomes true and
  the row disappears for good. Tables can still be set any time from the store
  page; a skipped store with tables simply never shows the card.
- No row → no card. Retail stores, cashiers' Home: unchanged.

## Rules

- New column `stores.table_setup_skipped` (boolean, not null, default false),
  never cast by the store changeset.
- `Tables.needing_setup(scope)` — one query, stores joined to their
  organization, effective type `coalesce(s.business_type, o.business_type)`;
  filtered to the scope's store, or to the organization's stores (the Repo
  guard on `stores`). Ordered by name.
- `Tables.skip_setup(admin, store_id)` — role checked in the database
  (`as_admin`), the store must be the admin's organization's (guard → not
  found = `{:error, :not_found}`), sets the flag. Idempotent.
- Home's `admin_overview` gains `table_setup: [%Store{}]`; the page's event
  `skip_table_setup` (id as integer or string) calls `skip_setup` with the
  current user and reloads the overview's `table_setup`.

## Not in scope

- Un-skipping from the UI (setting tables is the way back).
- Reminding cashiers.
