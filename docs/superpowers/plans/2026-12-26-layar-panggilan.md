# Layar panggilan Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Customers of a coffee store see, on a TV or their phone and without any login, which queue numbers are being made and which are ready.

**Architecture:** A store gets one random `screen_token`. `Zahlungs.QueueScreen` makes it, finds the store by it across organizations, and reads the numbers from `barista_orders`; it writes nothing else. `QueueScreenLive` is a public LiveView in its own `live_session` and root layout; it follows the broadcast the barista screen already uses and checks its link again at every look.

**Tech Stack:** Elixir, Phoenix LiveView, Ecto on MariaDB, `eqrcode` (already there). No new dependency.

**Spec:** `docs/superpowers/specs/2026-12-26-layar-panggilan-design.md`

## Global Constraints

- Coffee stores only; a retail store sees no change anywhere.
- The public page and its HTML carry the store's name, queue numbers and table numbers, and nothing else of an order: no customer or menu name, price, or database id (ids count every organization's orders).
- No link from the public page to another page of the app.
- "Siap diambil": 10 minutes from Selesai, newest first, 8 shown. "Sedang dibuat": oldest first, 20 shown. The rest is "+N lagi". Orders of the last 12 hours.
- The link: `/q/` and 10 characters of `abcdefghjkmnpqrstuvwxyz23456789`, from `:crypto`; read without regard to case.
- Only an admin of the store's organization, by the role in the database, makes or replaces a link; `screen_token` is never cast.
- `Barista`, `Sales` and the barista screen behave as before.
- Texts in Indonesian, code and commits in English; MD3 components; tests use made-up names.

## Review Focus

1. The link is replaced, or the store deactivated, while a TV shows the page: the numbers go away, and nothing crashes (Task 2).
2. Someone signed in to another organization opens the link: they see the link's store, with its own business type (Tasks 1 and 2).
3. More than 8 ready, then one is put back: the ninth, long ready, comes into view without a beep (Task 2).
4. A night shift past midnight: yesterday's 1 and today's 1 are two orders, and today's beeps (Task 2).
5. A sale voided after it was called: its number leaves at once (Task 1).

---

### Task 1: The link and the numbers

**Files:**
- Create: `priv/repo/migrations/20261226210000_add_screen_token_to_stores.exs`, `lib/zahlungs/queue_screen.ex`
- Modify: `lib/zahlungs/stores/store.ex`
- Test: `test/zahlungs/queue_screen_test.exs`

**Interfaces:**
- Consumes: `Barista.changed(store_id)`, `Barista.finish(scope, id)`, `Barista.undo(scope, id)`, `Zahlungs.Barista.Order`.
- Produces:
  - `QueueScreen.new_link(%User{} = admin, store_id) :: {:ok, %Store{}} | {:error, :not_admin | :not_found | :not_coffee}`; also replaces an existing one; broadcasts `Barista.changed/1`.
  - `QueueScreen.get_store(token) :: %Store{} | nil`: active and a coffee store; any term is accepted.
  - `QueueScreen.board(%Store{}, now \\ NaiveDateTime.utc_now()) :: %{making: [entry], ready: [entry]}`, `entry :: %{number: integer, table: integer | nil, key: String.t()}`, `key` = `"<day>-<number>"`. Whole lists: the page cuts them.

- [ ] **Step 1: Failing tests**
  - `new_link/2` → a token matching `~r/^[a-hjkmnp-z2-9]{10}$/`; again → another one, and the old finds nothing; subscribed → `{:barista_changed, store_id}`.
  - a cashier, an admin struct whose role in the database is `cashier` → `:not_admin`; another organization's store, `"abc"`, an unknown id → `:not_found`; a retail store → `:not_coffee`. None changes a token.
  - `Stores.update_store(store, %{"screen_token" => "x"})` leaves it as it was.
  - `get_store/1`: found also in upper case, with spaces around it, and while the process is in another organization (`in_org/2`), which stays the current one; nil for `nil`, `""`, `%{}`, `"abc"`, a deactivated store, one turned to retail, and one that follows an organization turned to retail.
  - `board/2`: two sales → `making` `[1, 2]`; `finish` 1 → `ready` `[1]`, `making` `[2]`; `undo` → back in front. Finished 1 then 2 → `ready` `[2, 1]`.
  - voided or returned, before and after `finish` → in neither list; a cancelled one put away → in neither.
  - `done_at` 9 min 59 s ago → there, 10 min → gone; paid 12 h 1 min ago → in neither list; another store's orders never.
  - a table order's sale → `table: 3`; the entry has exactly the keys `[:key, :number, :table]`.
- [ ] **Step 2: Run** `mix test test/zahlungs/queue_screen_test.exs` — Expected: FAIL, `QueueScreen` undefined.
- [ ] **Step 3: Migration** — `stores.screen_token`, string of 16, null; unique index. **Schema:** `field :screen_token, :string`, with a comment that only `QueueScreen.new_link/2` sets it.
- [ ] **Step 4: Implement.** `get_store/1` is one query joining the organization, `coalesce(s.business_type, o.business_type) == "coffee"` as in `Tables.needing_setup/1`, with `skip_org_id: true`; it doesn't touch the process's organization. `board/2` selects only the entry's columns, of `completed` sales.
- [ ] **Step 5: Run** with `barista_test.exs` and `stores_test.exs` — Expected: PASS. Migration down and up on the test database — Expected: both succeed.
- [ ] **Step 6: Commit** `feat(layar-panggilan): a store's screen link and its numbers`.

### Task 2: The customers' page

**Files:**
- Create: `lib/zahlungs_web/live/queue_screen_live.ex`, `lib/zahlungs_web/components/layouts/screen.html.heex`
- Modify: `lib/zahlungs_web/router.ex`, `lib/zahlungs_web/table_qr.ex`, `assets/js/app.js`, `lib/zahlungs_web/live/barista_live.ex`
- Test: `test/zahlungs_web/live/queue_screen_live_test.exs`, `test/zahlungs_web/table_qr_test.exs`, `test/zahlungs_web/live/barista_live_test.exs`

**Interfaces:**
- Consumes: Task 1; `Barista.subscribe/1`; `Hooks.SoundButton`; `push_event(socket, "beep", %{type: "ok"})`.
- Produces: `/q/:token`; `TableQr.link(path) :: String.t()` (the public address of a path, with `url_for/2`'s port rule) and `TableQr.qr(url) :: String.t()` (inline SVG); `url/1` and `svg/1` use them.

- [ ] **Step 1: Failing tests**
  - `get(conn, "/q/<token>")` as a guest, as a cashier of another organization and as a superadmin → 200 with the store's name and the numbers; no `href` to a page of the app (only the stylesheet), no "Menu", `<meta name="robots" content="noindex">`, title "Antrean · Kedai Contoh".
  - an order for "Sari" at table 3 of "Es Kopi Susu" → "Meja 3"; the HTML has neither "Sari", "Es Kopi Susu", "Rp" nor the order's or sale's id in a `data-`, `id` or `phx-value` attribute.
  - a wrong, replaced or retail link → "Link layar ini tidak berlaku. Minta link baru ke admin kedai." and no numbers.
  - open, then `new_link/2` and `{:barista_changed, id}` → that sentence; deactivated and `:tick` → that sentence; activated again and `:tick` → the numbers.
  - `finish` → the number moves to "Siap diambil" and one `beep`; at mount, on a new order, an `undo`, a void → none; `undo` then `finish` again → a beep.
  - 9 ready → 8 shown and "+1 lagi"; then `undo` of the newest → the ninth shows, no beep. 21 being made → 20 and "+1 lagi". No order → "Belum ada pesanan."
  - number 1 of yesterday ready, then number 1 of today → a beep.
  - `:tick` after 10 minutes → the number is gone.
  - `TableQr.link("/q/abc")` ends in `/q/abc`; `url_for/2`'s tests stay as they are.
  - barista screen: its cards carry `data-beeps` where they had `data-to-make`.
- [ ] **Step 2: Run** the three files — Expected: FAIL, no route.
- [ ] **Step 3: Implement**
  - `live_session :queue_screen, layout: false, root_layout: {ZahlungsWeb.Layouts, :screen}` in `pipe_through [:browser]`, no `on_mount`.
  - every look (mount, broadcast, 30-second tick) calls `get_store/1` and then `board/2`; subscribe and tick only when the link held at mount.
  - a beep when a `key` in the **whole** ready list wasn't in the whole ready list of the look before.
  - ready entries have `data-order` and `data-beeps` with the `key`, being-made ones neither, so `SoundButton.reconnected/0` beeps for a number that became ready during a break. In `app.js` `[data-to-make]` becomes `[data-beeps]`: the attribute says what it does on both screens.
  - look: two columns from `lg`, ready the wider; below, ready on top. The newest ready number largest, on `bg-primary text-on-primary`; sizes with `clamp()` so a 1080p TV reads from about 5 metres. Corner QR "Pantau dari HP" from `lg` only. Offline line and "Nyalakan suara" as on `/barista`.
- [ ] **Step 4: Run** — Expected: PASS. The sound script in Node (10 checks from the barista branch, with the new attribute) — Expected: 10 ok.
- [ ] **Step 5: Look** — sample page with made-up numbers at 375, 1280 × 720 and 1920 × 1080: 0, 3 and 8 ready with 20 being made, three-digit numbers — Expected: nothing cut off, no scrolling on the TV sizes; the corner QR reads as the page's own link.
- [ ] **Step 6: Commit** `feat(layar-panggilan): the customers' queue page`.

### Task 3: The admin's page, the way in, the docs

**Files:**
- Create: `lib/zahlungs_web/live/store_live/screen.ex`
- Modify: `lib/zahlungs_web/router.ex` (admin `live_session`, `/admin/stores/:id/screen`), `lib/zahlungs_web/live/store_live/index.ex`, `lib/zahlungs_web/components/md_components.ex` (`md_copy_button/1`), `CLAUDE.md`, `docs/IA.md`, `docs/DEPLOYMENT.md`
- Test: `test/zahlungs_web/live/store_screen_live_test.exs`

**Interfaces:**
- Consumes: `QueueScreen.new_link/2`; `TableQr.link/1`, `TableQr.qr/1`; `md_dialog`.
- Produces: events `create`, `ask_replace`, `cancel_replace`, `confirm_replace`; `md_copy_button` attr `what` (default `"nomor"`, so its other uses keep their label).

- [ ] **Step 1: Failing tests**
  - a cashier → turned away; another organization's store → `Ecto.NoResultsError`; a retail store → "khusus cabang kedai kopi" and no button.
  - no link yet → "Buat link" and the sentence that the screen follows Selesai on Layar barista; `create` → the address, "Salin link", "Buka layar" (new tab, `rel="noopener"`) and the QR.
  - `ask_replace` → "Layar dan HP yang memakai link lama langsung berhenti."; `cancel_replace` keeps the link; `confirm_replace` replaces it; `confirm_replace` without the popup, and `create` when there is a link already, change nothing.
  - Toko: "Layar panggilan" → `/admin/stores/:id/screen` beside "Meja (N)" for a coffee store, absent for a retail one.
- [ ] **Step 2: Run** — Expected: FAIL. **Step 3: Implement**, in the manner of `TableLive.Index`. **Step 4: Run** with `table_live_test.exs`, `store_live_test.exs` and the tests that use `md_copy_button` — Expected: PASS.
- [ ] **Step 5: Docs** — CLAUDE.md (`queue_screen.ex`, `/q/:token`, `data-beeps`), IA.md (sitemap, access table: also for guests), DEPLOYMENT.md §9: the migration must run **before** the restart, since every read of a store asks for the new column; devices that work; touch the screen once for sound.
- [ ] **Step 6: Commit** `feat(layar-panggilan): the admin's screen link`.

## Final checks

- `mix format --check-formatted`, `mix compile --warnings-as-errors`, `mix credo --all`, `mix sobelow` (a public page) — Expected: clean, or for sobelow nothing new.
- The full suite — Expected: 0 failures. The central-services tests share the test database with other sessions: run that group when no other `mix test` is on it.
- One fresh review of the whole branch.
- The migration on the dev database once the suite is green. Merge and push only when asked.
