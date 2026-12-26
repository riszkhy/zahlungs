# Pengingat penyiapan meja Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A coffee admin's Home suggests setting up tables (QR) for each coffee store with none, until it is set up or the admin says the store doesn't use table orders.

**Architecture:** A new flag `stores.table_setup_skipped`; `Zahlungs.Tables` finds the stores that need setup (one query) and skips one; `Home.admin_overview` carries the list; `HomeLive` renders a card with two buttons per store and handles the skip.

**Tech Stack:** Phoenix 1.8 / LiveView 1.2, Ecto + MySQL.

**Spec:** `docs/superpowers/specs/2026-12-19-pengingat-meja-design.md`

## Global Constraints

- Card title "Siapkan pesan meja"; row text "{store name} belum punya meja. Pelanggan bisa memesan sendiri lewat QR di meja."; buttons "Atur meja & QR" (→ `/admin/stores/:id/tables`) and "Tidak pakai pesan meja".
- A store needs setup when: active, effective type coffee (`coalesce(s.business_type, o.business_type) == "coffee"`), `table_count == 0`, `table_setup_skipped == false`.
- `table_setup_skipped` is never cast by `Store.changeset/2`.
- Only admins; role read from the database. Never a store id from params without the Repo org guard.
- Tests touching tables are `async: false`. Made-up names only (Kedai Contoh, Budi).

## Review Focus

1. A store of another organization passed to `skip_setup` → `{:error, :not_found}`, nothing changed (test in Task 1).
2. A cashier sending `skip_table_setup` → refused, flag unchanged (test in Task 1 via `skip_setup` with a cashier → `{:error, :not_admin}`).
3. An inactive coffee store, or a retail store under a coffee organization (own type "retail") → no row (Task 1 tests).
4. A store following a coffee organization (`business_type` nil) → a row (Task 1 test).
5. The event's id arriving as a string or an integer both work (Task 2 test).

---

### Task 1: The flag and `Tables.needing_setup/1`, `Tables.skip_setup/2`

**Files:**
- Create: `priv/repo/migrations/20261219100000_add_table_setup_skipped_to_stores.exs`
- Modify: `lib/zahlungs/stores/store.ex`, `lib/zahlungs/tables.ex`
- Test: `test/zahlungs/tables_test.exs`

**Interfaces:**
- Produces: `Tables.needing_setup(%Scope{}) :: [%Store{}]` (by name; scope's store only when `scope.store`, else the organization's); `Tables.skip_setup(%User{}, store_id :: integer | binary) :: {:ok, %Store{}} | {:error, :not_admin | :not_found}`.

- [ ] **Step 1: Write the failing tests** in a new `describe "setup reminder"` of `tables_test.exs`:
  - `"a coffee store with no tables needs setup, until it has tables"`: `store = coffee_store_fixture(%{name: "Kedai Contoh"})`; `store.id in ids(Tables.needing_setup(Scope.for_user(admin, "all")))`; after `Tables.set_count(admin, store, 2)` it is not.
  - `"a skipped store doesn't"`: `{:ok, %{table_setup_skipped: true}} = Tables.skip_setup(admin, store.id)`, then not in the list; `skip_setup(admin, "#{store.id}")` again → `{:ok, _}`.
  - `"retail, inactive and one store chosen"`: retail store (`business_type: "retail"`) and an inactive coffee store (`Stores.set_store_active(s, false)`) are not in the list; with `Scope.for_user(admin, other_coffee.id)` the list is exactly `[other_coffee.id]` though `store` also needs setup.
  - `"a store following a coffee organization"`: set the default org's `business_type` to "coffee" (`Repo.update_all` on organizations by id), `store_fixture()` (type nil) is in the list.
  - `"only an admin, only the organization's stores"`: `skip_setup(cashier, store.id) == {:error, :not_admin}`; a coffee store made `in_org(organization_fixture(), ...)` → `skip_setup(admin, that.id) == {:error, :not_found}`, and `Repo.get!(Store, id, skip_org_id: true).table_setup_skipped == false` for both.

  Helper `ids(list) = Enum.map(list, & &1.id)`; compare with `in`, not equality on the whole list (the default org holds other test stores) except for the one-store scope.

- [ ] **Step 2: Run** `mix test test/zahlungs/tables_test.exs` — Expected: FAIL (undefined `needing_setup/1`, `skip_setup/2`).

- [ ] **Step 3: Implement**
  - Migration: `alter table(:stores), add :table_setup_skipped, :boolean, null: false, default: false`.
  - Schema: `field :table_setup_skipped, :boolean, default: false` with a comment "Set only by Zahlungs.Tables.skip_setup/2, never cast."
  - `needing_setup/1`: one `from s in Store, join: o in assoc(s, :organization)` with the Global Constraints conditions, `order_by: s.name`; add `where: s.id == ^scope.store.id` when the scope has a store.
  - `skip_setup/2`: `as_admin(admin, fn -> ... end)`; parse the id (integer or digits string, else `:not_found`); `Repo.get(Store, id)` (guarded) → nil = `{:error, :not_found}`; else `change(table_setup_skipped: true) |> Repo.update()`.

- [ ] **Step 4: Run** `mix test test/zahlungs/tables_test.exs` — Expected: all pass.

- [ ] **Step 5: Commit** `feat(pengingat-meja): find the coffee stores without tables, and skip one`.

### Task 2: The card on Home

**Files:**
- Modify: `lib/zahlungs/home.ex`, `lib/zahlungs_web/live/home_live.ex`, `CLAUDE.md` (home.ex bullet), `docs/IA.md` (`/home` section)
- Test: `test/zahlungs/home_test.exs`, `test/zahlungs_web/live/home_kedai_test.exs`

**Interfaces:**
- Consumes: Task 1's `Tables.needing_setup/1`, `Tables.skip_setup/2`.
- Produces: `admin_overview(...).table_setup :: [%Store{}]`; HomeLive event `"skip_table_setup"` with `%{"id" => id}`.

- [ ] **Step 1: Write the failing tests**
  - `home_test.exs`: `"table_setup lists the coffee stores without tables"`: a fresh coffee store's id is in `Enum.map(Home.admin_overview(scope).table_setup, & &1.id)` for its own scope; a retail store's own scope → `[]`.
  - `home_kedai_test.exs`, new `describe "Siapkan pesan meja"` (its own coffee store without tables, made in the test; the module setup's store has 2 tables):
    - `"a coffee admin sees the card for a store without tables"`: GET `/home` as an admin with that store chosen (`log_in_user` + session store as the existing tests do, or `mount_live(..., store: id)` + `html/1`): contains `id="table-setup"`, "Siapkan pesan meja", "Kedai Baru belum punya meja", `href="/admin/stores/#{id}/tables"`, "Tidak pakai pesan meja".
    - `"no card once the store has tables"`: the module setup's store (2 tables) chosen → no `id="table-setup"`.
    - `"Tidak pakai pesan meja hides it for good"`: `mount_live(HomeLive, admin, store: id)`, `event(view, "skip_table_setup", %{"id" => "#{id}"})` → html has no `id="table-setup"`; a fresh mount has none either. Another store with the integer id `%{"id" => id}` works the same.
    - `"a cashier's home has no card"`: the coffee cashier's `/home` has no `id="table-setup"`.

- [ ] **Step 2: Run** `mix test test/zahlungs/home_test.exs test/zahlungs_web/live/home_kedai_test.exs` — Expected: the new tests FAIL.

- [ ] **Step 3: Implement**
  - `Home.admin_overview`: add `table_setup: Tables.needing_setup(scope)`; doc bullet.
  - `HomeLive`: section `id="table-setup"` right after `#needs-action`, `:if={@overview.table_setup != []}`, one row per store with the copy from Global Constraints, a link button and a `phx-click="skip_table_setup" phx-value-id={store.id}` button. `handle_event("skip_table_setup", %{"id" => id}, socket)` → `Tables.skip_setup(current user, id)`; on `{:ok, _}` and on errors alike, reassign `overview.table_setup` from `Tables.needing_setup(scope)` (an error just flashes "Tidak bisa diubah."). Only reachable for admins (the section renders only for them; the context checks the role anyway).
  - Docs: `CLAUDE.md` home.ex bullet and `docs/IA.md` `/home` mention the card.

- [ ] **Step 4: Run** the two test files — Expected: all pass. Then `mix format --check-formatted` and `mix credo` — Expected: clean.

- [ ] **Step 5: Commit** `feat(pengingat-meja): suggest table setup on a coffee admin's home`.

## Closing checks

- Stop any dev server; `mix test` — Expected: 0 failures.
