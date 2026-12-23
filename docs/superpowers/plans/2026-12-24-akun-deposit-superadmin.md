# Akun Deposit Superadmin Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Only the platform operator changes deposit accounts and which one a store sells from; an organization's admin keeps the daily work on accounts that exist.

**Architecture:** A new context module, `Deposits.Desk`, is the operator's only door (role from the database, explicit organization id). `Deposits` loses create and update, and `Store.changeset/2` no longer casts `deposit_account_id`. The account form moves from the admin's page to a platform LiveView.

**Tech Stack:** Phoenix 1.8, LiveView 1.2, Ecto, MariaDB. No new dependencies, no migration.

**Spec:** `docs/superpowers/specs/2026-12-24-akun-deposit-superadmin-design.md`

## Global Constraints

- The operator's process has no organization: owned tables are read with `org_id: <id>` in the Repo options, never with an organization from params that wasn't looked up first.
- Secret credentials are write-only: never in the HTML, never kept in the assigns.
- No application function creates a deposit account; test fixtures insert through `Account.changeset/2`.
- UI text Indonesian, exact strings from the spec; MD3 components on platform pages.
- Made-up names only. Tests never call SBI. Tests touching the wallet or central tables are `async: false`.
- Commits: `type(akun-deposit-superadmin): subject`, with the Co-Authored-By line.

## Review Focus

- A crafted `save` on the admin's store form or branch wizard with `deposit_account_id`: ignored, the store keeps the account it had.
- An account or store id of another organization, not a number, or huge, in the operator's addresses and events: "not found", never a crash or a change.
- Saving the account form with blank secrets, or after another tab saved: stored secrets survive.
- An admin saving their store's name after the operator assigned an account: the assignment stays.
- A deactivated account still assigned to a store: the store's select shows that it is inactive, and saving the form unchanged doesn't silently drop it.

---

### Task 1: The operator's door

**Files:**
- Create: `lib/zahlungs/deposits/desk.ex`, `test/zahlungs/deposits/desk_test.exs`
- Modify: `lib/zahlungs/deposits.ex` (`estimated_balance/1` passes `org_id: account.organization_id`), `lib/zahlungs/deposits/account.ex` (`unsafe_validate_unique` with `repo_opts: [org_id: organization_id]`), `lib/zahlungs/stores/store.ex`

**Interfaces:**
- Produces, all in `Zahlungs.Deposits.Desk`; ids are integers or their text:
  - `overview(operator, organization_id) :: {:ok, %{organization: org, accounts: [%{account: a, balance: Decimal, stores: integer}], stores: [store]}} | {:error, :not_platform_admin | :not_found}`
  - `get_account(operator, organization_id, id) :: {:ok, account} | {:error, :not_platform_admin | :not_found}`
  - `update_account(operator, organization_id, id, attrs) :: {:ok, account} | {:error, changeset | :not_platform_admin | :not_found}`; reads the row again `FOR UPDATE` in its transaction
  - `assign_store(operator, organization_id, store_id, account_id | nil | "") :: {:ok, store} | {:error, :not_platform_admin | :not_found | :inactive_account}`; the store's current account is always accepted
- Produces: `Store.deposit_account_changeset(store, account_id)`

- [ ] **Step 1: Write the failing tests** (`async: true`), calling the Desk after `Repo.put_org_id(nil)`:
  - "is for the platform operator only": an admin of that organization, a cashier, and a superadmin demoted since get `:not_platform_admin` from all four functions; nothing changes.
  - "shows an organization's accounts and stores": two accounts, one top-up of 500000, one store assigned → balances 500000 and 0, store counts 1 and 0; another organization's account isn't listed.
  - "changes an account and keeps secrets left blank": name changed with `"secret" => ""`; `Deposits.provider/1` still returns the stored secret; a name used by another account of that organization → error on `:name`; the same name in another organization passes.
  - "another tab's credentials survive": read the account, save a new secret, then save only a name → the new secret stays.
  - "assigns, changes and clears a store's account": id, then `""` → nil; an inactive one → `:inactive_account`; the inactive account already assigned → `{:ok, store}`.
  - "ids of another organization, or no ids, aren't found": other organization's account and store, `"abc"`, `"99999999999999999999"` → `:not_found`.
- [ ] **Step 2:** `mix test test/zahlungs/deposits/desk_test.exs` — Expected: FAIL, `Zahlungs.Deposits.Desk` undefined.
- [ ] **Step 3:** Implement. Operator and organization through `ServiceWallets.get_organization/2`.
- [ ] **Step 4:** `mix test test/zahlungs/deposits/desk_test.exs test/zahlungs/deposits_test.exs` — Expected: PASS.
- [ ] **Step 5:** Commit `feat(akun-deposit-superadmin): the operator's door to deposit accounts`.

### Task 2: The operator's pages

**Files:**
- Create: `lib/zahlungs_web/live/platform_live/deposits.ex` (`PlatformLive.Deposits`, actions `:index`, `:edit`), `test/zahlungs_web/live/platform_live/deposits_test.exs`
- Modify: `lib/zahlungs_web/router.ex` (`/platform/balances/:id/deposits`, `/platform/balances/:id/deposits/:account_id`), `lib/zahlungs_web/live/platform_live/balances.ex`, its test

**Interfaces:**
- Consumes: Task 1's `Desk`; `Deposits.change_account/2`, `credential_fields/1`, `public_credential_values/1`, `credentials_saved?/1`, `callback_by_ref?/1`.
- Produces: the two addresses; events `validate`, `save` (`%{"account" => params}`), `assign` (`%{"store_id" => id, "account_id" => id}`).

- [ ] **Step 1: Write the failing tests:**
  - "is for the operator only": `get/2` as admin and cashier is redirected; as operator 200.
  - "lists accounts and stores, without a way to add one": names, "Manual"/"API", "Aktif"/"Nonaktif", balance; `refute =~ "Akun baru"`; an organization without accounts shows "Usaha ini tidak punya akun deposit sendiri."
  - "saves an account and never shows its secrets": SBI account with member ID "MM77", pin "4321" → "MM77" shown, "4321" not, also after a failed save; saving goes back to the list with "Akun deposit … disimpan."
  - Move from `deposit_live_test.exs`, now with `action: :edit`: the callback URL and "tersimpan" follow the chosen provider; the credential fields per provider.
  - "gives a store another account": event `assign`, flash "Akun deposit … disimpan untuk …"; a deactivated assigned account is listed as "(nonaktif)" and selected.
  - "crafted ids": `assign` with another organization's store or account, or maps → flash error, nothing changed; an unknown address → "Usaha tidak ditemukan." or "Akun tidak ditemukan." with a redirect.
  - In the balances test: "links to the accounts only when there are some" ("Akun deposit sendiri: 1 akun"); the switch-back popup says "Usaha ini tidak punya akun deposit, jadi layanannya berhenti dijual." only without accounts.
- [ ] **Step 2:** `mix test test/zahlungs_web/live/platform_live/deposits_test.exs` — Expected: FAIL, `PlatformLive.Deposits` undefined.
- [ ] **Step 3:** Implement. Secret inputs as in `PlatformLive.CentralAccount` (ids with a `form_key`, `phx-update="ignore"`); typed secrets are dropped from the form's params before they are assigned.
- [ ] **Step 4:** `mix test test/zahlungs_web/live/platform_live/deposits_test.exs test/zahlungs_web/live/platform_live/balances_test.exs` — Expected: PASS.
- [ ] **Step 5:** Commit `feat(akun-deposit-superadmin): the operator sets an organization's deposit accounts`.

### Task 3: Closing it for an organization's admin

**Files:**
- Modify: `lib/zahlungs/deposits.ex` (remove `create_account`, `update_account`, `account_options`, `list_active_accounts`), `lib/zahlungs/stores/store.ex` (no cast of `deposit_account_id`), `lib/zahlungs_web/router.ex` (drop `/admin/deposits/new`, `/:id/edit`), `lib/zahlungs_web/live/deposit_live/{index,reconcile}.ex`, `lib/zahlungs_web/live/store_live/{form_fields,index,register}.ex`, `lib/zahlungs_web/live/service_wallet_live.ex`, `lib/zahlungs_web/live/service_live/index.ex`, `lib/zahlungs_web/components/layouts.ex`
- Modify: `test/support/fixtures/services_fixtures.ex` and the tests that called the removed functions
- Test: `deposit_live_test.exs`, `store_live_test.exs`, `service_wallet_live_test.exs`, `service_live_test.exs`, `stores_test.exs`

**Interfaces:**
- Produces: fixtures `deposit_account_fixture/1` (inserts through `Account.changeset/2`), `change_deposit_account/2`, `assign_account/2` (through `Store.deposit_account_changeset/2`), same results as before; `Deposits.any_account?() :: boolean`.

- [ ] **Step 1: Write the failing tests:**
  - deposits page: `refute =~ "Akun baru"`, no edit link; `get("/admin/deposits/#{id}/edit")` is a 404; top-up, reconcile, review keep working (existing tests).
  - store form and branch wizard: no "Akun deposit" field; `save` with `"deposit_account_id"` of another active account leaves the store's account; saving a name keeps it; `Stores.create_store/1`, `register_branch/2` ignore it.
  - balance page: "Akun deposit sendiri" links to `/admin/deposits` only with an account; without one the text is "Layanan belum diaktifkan untuk usaha Anda. Hubungi pengelola Zahlungs."; the menu has "Saldo layanan" and no "Deposit".
  - cashier's services page without an account: "Layanan belum aktif di toko ini. Minta admin menghubungi pengelola Zahlungs."
  - a store with an assigned account still records a service (`Services.record/3`).
- [ ] **Step 2:** Run those five files — Expected: the new tests FAIL, the old ones pass.
- [ ] **Step 3:** Implement; delete the admin tests for creating and editing accounts that Task 2 replaced.
- [ ] **Step 4:** `mix compile --force --warnings-as-errors`, then the five files, `deposits_test.exs`, `monitoring_test.exs`, `services_api_test.exs`, `services_test.exs` — Expected: no warnings, PASS.
- [ ] **Step 5:** Commit `feat(akun-deposit-superadmin): an organization's admin no longer sets deposit accounts`.

### Task 4: Docs and the whole suite

**Files:**
- Modify: `CLAUDE.md`, `docs/IA.md`, `docs/SAAS-multi-pemilik.md`, `docs/DEPLOYMENT.md`

- [ ] **Step 1:** Describe the new pages, who sets accounts, `Deposits.Desk`, and in the SBI trial steps that the account form is the operator's.
- [ ] **Step 2:** `mix format --check-formatted`, `mix credo`, then the full suite in its groups — Expected: clean, 0 failures.
- [ ] **Step 3:** Commit `docs(akun-deposit-superadmin): who sets deposit accounts`.
