# Pengajuan Isi Saldo Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An organization's admin asks for a balance top-up with a transfer proof; the platform operator approves or rejects it.

**Architecture:** Requests live in their own table and context (`Zahlungs.TopupRequests`). Approving locks the request and writes the balance through `Zahlungs.ServiceWallets`, in one transaction. Proofs are private files served by a controller. The operator's review popup is a shared component module used by both `PlatformLive.Balances` actions, as `ServiceCorrection` is.

**Tech Stack:** Phoenix LiveView (uploads), Ecto/MyXQL. No new dependencies.

**Spec:** `docs/superpowers/specs/2026-12-23-pengajuan-saldo-design.md`

## Global Constraints

- UI text Indonesian; code, comments and commits English; LF line endings. Commit prefix `feat(pengajuan-saldo)`.
- Submit and cancel: role `admin`, organization `active`. Decide and set the account: role `superadmin`. Role and organization come from the database, never from the struct, session or params.
- Amount: whole rupiah, 1 to 1,000,000,000. Note and reasons ≤ 200, trimmed.
- Proof: one JPEG/PNG/WebP judged by its bytes, ≤ 2,000,000 bytes; the browser shrinks it to 1600 px (product photos stay 800).
- At most 3 `pending` requests per organization.
- `pending` → `approved` | `rejected` | `cancelled`, then final.
- Stored under `<uploads_dir>/topup_proofs/<organization_id>/<32 hex>.<ext>`; served only by the two proof routes, with `cache-control: private, no-store` and `x-content-type-options: nosniff`.
- Test data is made up (Bank Contoh, 1234567890, Pengelola Contoh). Don't assert that shared tables are empty. No dev server while the full suite runs; never two suites at once.

## Review Focus

- Approve in two tabs, or approve after the admin cancelled → the balance changes at most once, the late one gets a message (Tasks 2, 4).
- The admin of organization B opens A's proof by id → 404 (Task 3).
- A failed or refused submit → no file left on disk; the picked proof isn't lost when only the amount was wrong (Tasks 2, 3).
- The operator clears the account while an admin has the form open → refused with a message (Tasks 2, 3).
- The proof file is missing from disk → 404 on the image, the popup still opens (Task 4).

---

### Task 1: The operator's account, and shared pieces

**Files:**
- Create: `priv/repo/migrations/20261223100000_create_topup_requests.exs`, `lib/zahlungs/platform_settings.ex`, `lib/zahlungs/platform_settings/settings.ex`, `lib/zahlungs/images.ex`, `lib/zahlungs_web/live/platform_live/topup_account.ex`
- Modify: `lib/zahlungs/catalog/photos.ex`, `lib/zahlungs_web/amount_input.ex`, `lib/zahlungs_web/live/platform_live/balances.ex`, `lib/zahlungs_web/router.ex`
- Test: `test/zahlungs/platform_settings_test.exs`, `test/zahlungs/images_test.exs`, `test/zahlungs_web/amount_input_test.exs` (extend if present), `test/zahlungs_web/live/platform_live/topup_account_test.exs`

**Interfaces (produces):**
- `PlatformSettings.topup_account() :: nil | %{bank_name, account_number, account_holder}`; `topup_account_label() :: nil | "Bank Contoh 1234567890 a.n. Pengelola Contoh"`
- `PlatformSettings.set_topup_account(superadmin, attrs) :: {:ok, account | nil} | {:error, :not_platform_admin | %Ecto.Changeset{}}`; all three blank clears it
- `Images.check(bytes, max_bytes) :: {:ok, ext} | {:error, :invalid_image | :too_large}`; `Images.random_name(ext) :: String.t()`
- `AmountInput.strict(typed) :: {:ok, plain} | {:error, message}` with the three rules now private in `Balances` (minus, format), so both pages share them

- [ ] **Step 1: Migration.** Both tables exactly as in the spec. `wallet_topup_requests`: `organization_id` not null, `amount` decimal(15,2), `proof` string(40), `note` and `decision_note` string(200), `transfer_to` string(200), `status` string(20) default `pending`, `requested_by_id` and `decided_by_id` nilify, `decided_at`, `entry_id` references `service_wallet_entries` (unique, null allowed); indexes `[:organization_id, :id]`, `[:status, :id]`. `platform_settings`: the three `topup_*` columns, all nullable; the one row has id 1.
- [ ] **Step 2: Failing tests:**
  - the account is nil at first; saved and read back; trimmed; number other than 5-20 digits, or one field missing, refused; three blanks clear it
  - an admin, also as `%{admin | role: "superadmin"}`, gets `:not_platform_admin`
  - `Images.check`: the three types, a text file, a file above the limit; product photo tests stay green
  - `AmountInput.strict`: `"1.500.000"`, `"1.500.000,00"` ok; `"-5.000"` "isi tanpa tanda minus"; `"1500000.00"`, `"1,500,000"` "tulis seperti 1.500.000"; `""` → `{:ok, ""}`
  - `/platform/balances/account`: superadmin 200, admin redirected, guest to log in; save and clear show a flash
- [ ] **Step 3:** Run those files. Expected: FAIL.
- [ ] **Step 4: Implement.** The route goes **before** `/balances/:id`. `Photos.detect_type/1` stays public and delegates.
- [ ] **Step 5:** Run them plus `test/zahlungs/catalog/photos_test.exs` and `balances_test.exs`. Expected: PASS.
- [ ] **Step 6:** Commit `feat(pengajuan-saldo): the operator's transfer account`, with the spec and this plan.

### Task 2: Requests and decisions

**Files:**
- Create: `lib/zahlungs/topup_requests.ex`, `lib/zahlungs/topup_requests/request.ex`, `lib/zahlungs/topup_requests/proofs.ex`
- Modify: `lib/zahlungs/service_wallets.ex`
- Test: `test/zahlungs/topup_requests_test.exs`

**Interfaces:**
- Consumes: Task 1.
- Produces, `ServiceWallets.add_topup(superadmin, organization_id, attrs)`: `top_up/3` for a caller's own transaction; rolls it back with the reason, doesn't broadcast. `ServiceWallets.announce_change(organization_id)`. `top_up/3` keeps its behaviour.
- Produces, `TopupRequests`:
  - `submit(admin, attrs, proof_bytes | nil) :: {:ok, request} | {:error, :not_admin | :not_active | :no_account | :too_many | :proof_required | :invalid_image | :too_large | changeset}`; attrs `"amount"`, `"note"`
  - `change_request(attrs)`; `cancel(admin, id) :: {:ok, _} | {:error, :not_admin | :not_found | :not_pending}`
  - `approve(superadmin, id, amount, reason) :: {:ok, _} | {:error, :not_platform_admin | :not_found | :not_pending | :not_active | :reason_required | changeset}`; reason needed when the amount differs
  - `reject(superadmin, id, reason)`: same errors without `:not_active`
  - `list_for(organization_id, limit:, offset:)`, `count_for/1`, `list_pending(superadmin) :: {:ok, [request]}` oldest first with `organization` and `requested_by`, `get_request(superadmin, id)`
  - `proof(user, id) :: {:ok, path, content_type} | {:error, :not_found}`: superadmin any, admin own organization only, by the database
  - `subscribe(:all | organization_id)` → `{:topup_requests_changed, organization_id}`

- [ ] **Step 1: Failing tests**, the spec's "Pengujian" list for this layer, and:
  - approving writes one `topup` entry whose note names the request, links `entry_id`, and moves the balance; a second approve, and approve after reject or cancel, is `:not_pending` with the balance unchanged
  - a different amount without a reason is `:reason_required`; with one, the entry has the approved amount and the request keeps the asked one
  - a suspended organization: approve `:not_active` and still pending, reject works
  - the 4th pending is `:too_many`; after one is decided it is accepted
  - every refused submit leaves the organization's proof folder without a new file
  - admin B can't cancel or read A's; a cashier can't read a proof; `"abc"`, nil and a huge id are `:not_found`
  - changing the account later leaves `transfer_to` as it was
  - both topics hear a submit and a decision; `{:service_wallet_changed, id}` only after an approval, none after a refusal
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3: Implement.** `submit`: checks, write the file, then a transaction that locks the `organizations` row, counts pending, inserts; the file is removed on any failure. Decisions: lock the request `FOR UPDATE`, check `pending`, then write. Broadcast after commit.
- [ ] **Step 4:** Run it plus `service_wallets_test.exs`. Expected: PASS.
- [ ] **Step 5:** Commit `feat(pengajuan-saldo): request a top-up, and decide on it once`.

### Task 3: The admin's side

**Files:**
- Create: `lib/zahlungs_web/controllers/topup_proof_controller.ex`, `lib/zahlungs_web/components/topup_request_list.ex`
- Modify: `lib/zahlungs_web/live/service_wallet_live.ex`, `lib/zahlungs_web/router.ex` (`/admin/service-balance/requests/:id/proof`, `/platform/balance-requests/:id/proof`), `assets/js/app.js` (`PhotoResize` reads `data-max-side`, default 800)
- Test: `test/zahlungs_web/live/service_wallet_live_test.exs`, `test/zahlungs_web/controllers/topup_proof_controller_test.exs`

**Interfaces:**
- Produces: `TopupRequestList.requests/1` (attrs `requests`, `store`, `proof_path` function, slot `action`), reused by Task 4.
- Events: `open_request`, `change_request`, `submit_request` `%{"request" => %{"amount", "note"}}`, `close_request`, `cancel_request` `%{"id"}`, `requests_page` `%{"to"}`.

- [ ] **Step 1: Failing tests:**
  - without an account: no button, `open_request` refused with a flash; with one: the popup shows bank, number (copy button) and holder
  - the submit handler with proof bytes held in `:pending_proof` (as the product form's `:pending_photo`) records it, shows "Menunggu", closes the popup; a second `submit_request` records nothing
  - a wrong amount keeps the popup, the typed text and the proof; no proof: "Pilih foto bukti transfer."
  - the 4th: "Masih ada 3 pengajuan yang menunggu."
  - Batalkan with an integer and a string id; one already approved: "Pengajuan ini sudah diputuskan."
  - approved with another amount shows both the amount and the reason; the decider is "Pengelola Zahlungs", never an email
  - `{:topup_requests_changed, id}` refreshes the list
  - proof controller: own admin 200 with the type and both headers; other admin, cashier, unknown id and a missing file 404 (a cashier: redirected by the route); superadmin 200 on the platform route
  - `/uploads/topup_proofs/...` is not served
- [ ] **Step 2:** Run them. Expected: FAIL.
- [ ] **Step 3: Implement.** `allow_upload(:proof, accept: ~w(.jpg .jpeg .png .webp), max_entries: 1, max_file_size: 2_000_000)`. "Batalkan" asks with `data-confirm`.
- [ ] **Step 4:** Run them plus `test/zahlungs_web/controllers/uploads_test.exs`. Expected: PASS.
- [ ] **Step 5:** Commit `feat(pengajuan-saldo): an admin asks for a top-up with a proof`.

### Task 4: The operator's side, and the docs

**Files:**
- Create: `lib/zahlungs_web/components/topup_review.ex`
- Modify: `lib/zahlungs_web/live/platform_live/balances.ex`, `CLAUDE.md`, `docs/IA.md`, `docs/SAAS-multi-pemilik.md`, `docs/DEPLOYMENT.md`
- Test: `test/zahlungs_web/live/platform_live/balance_requests_test.exs`

**Interfaces:**
- Events: `check_request` `%{"id"}`, `review_approval` `%{"approval" => %{"amount", "reason"}}`, `confirm_approval`, `back_approval`, `reject_request` `%{"reason"}`, `close_check` `%{"step"}`. The popup is one assign, `checking`, with `step: :form | :review | :reject`, and `confirm_approval` obeys `:confirm_pause_ms` like `confirm`.

- [ ] **Step 1: Failing tests:**
  - "Pengajuan (N)" lists pending ones of every organization, oldest first, with name and amount; the tab title starts with "(N)"; a new one appears on the message
  - Periksa → amount prefilled → review shows before and after → confirm approves; flash "Pengajuan Toko Contoh disetujui, saldo ditambah Rp 1.000.000."
  - a changed amount without a reason stays on the form with "isi alasan bila jumlahnya diubah"
  - reject without a reason: "isi alasan penolakan"; with one it is rejected and the balance unchanged
  - a second confirm, a confirm inside the pause, and one without a popup do nothing
  - decided elsewhere, or cancelled by the admin, while the popup is open: "Pengajuan ini sudah diputuskan.", popup closed, list refreshed
  - a suspended organization: no Setujui button, Tolak works
  - `/platform/balances/:id` shows that organization's requests only, decided ones too
  - links to "Rekening tujuan"; without an account a hint says requests are closed
- [ ] **Step 2:** Run it. Expected: FAIL.
- [ ] **Step 3: Implement.**
- [ ] **Step 4:** Run it plus `balances_test.exs`. Expected: PASS.
- [ ] **Step 5: Docs:** module, tables, pages, private proofs; `DEPLOYMENT.md`: proofs live in `UPLOADS_DIR`, are backed up, and a reverse proxy must not serve that folder itself.
- [ ] **Step 6:** Commit `feat(pengajuan-saldo): the operator approves or rejects a request`.

## Closing checks

- `mix format --check-formatted` and `mix credo`: clean.
- `mix test` with no dev server running: 0 failures; keep the log until the final report.
- In the browser, read only: the admin's popup and the picked photo's preview. Submitting on the dev database needs the user's yes first.
- `mix ecto.rollback` is **not** run.
