# Penyimpanan S3 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Product photos and transfer proofs live in a private S3 bucket when one is configured, with the server's disk as a copy.

**Architecture:** `Zahlungs.Uploads` is the one door to stored files (`put`, `fetch`, `delete` by key); `Photos` and `Proofs` keep their own rules and call it. `Uploads.S3` speaks S3 over `:httpc` with its own Signature V4. Addresses and access checks stay as they are.

**Tech Stack:** Elixir, OTP `:httpc` / `:crypto`, Phoenix 1.8. No new dependencies, no migration.

**Spec:** `docs/superpowers/specs/2026-12-24-penyimpanan-s3-design.md`

## Global Constraints

- Without S3 settings everything behaves as today; dev and test have none.
- Keys: `products/<org id>/<32 hex>.<ext>`, `topup_proofs/<org id>/<32 hex>.<ext>`; address style `<endpoint>/<bucket>/<key>`; HTTPS only, TLS verified, no redirects followed.
- The secret key never appears in a log, an exception or a command's output.
- Failed upload: nothing is saved, "Foto belum bisa disimpan. Coba lagi.". Failed delete: a log line only.
- Proofs: `cache-control: private, no-store`, checked by `TopupRequests.proof/2` as today.
- Tests never call a real provider. Tests that turn S3 on change application config: `async: false`.
- Commits: `type(penyimpanan-s3): subject`, with the Co-Authored-By line.

## Review Focus

- S3 slow or down while a cashier opens the menu, and while an admin saves: an error in bounded time, no crash, what was typed kept.
- Made-up photo addresses, many at once: no request to S3 for an address no product has.
- Two requests for the same missing photo, or a download cut halfway: never a partial file served.
- A settings mistake (blank variable, endpoint with a trailing slash or a bucket path, `http://`): said clearly at boot or by the check.
- A failed save after the upload: neither store keeps the new file, and the old photo is still there.

---

### Task 1: Talking to S3

**Files:**
- Create: `lib/zahlungs/uploads/s3.ex`, `lib/zahlungs/uploads/s3/sign.ex`
- Test: `test/zahlungs/uploads/sign_test.exs`, `test/zahlungs/uploads/s3_test.exs`

**Interfaces:**
- Produces:
  - `S3.Sign.headers(method, url, headers, body_hash, credentials, region, now) :: [{name, value}]` (adds `host`, `x-amz-date`, `x-amz-content-sha256`, `authorization`)
  - `S3.put(config, key, bytes, content_type) :: :ok | {:error, reason}`
  - `S3.get(config, key) :: {:ok, bytes} | {:error, :not_found | reason}`
  - `S3.size(config, key) :: {:ok, integer} | {:error, :not_found | reason}` (HEAD)
  - `S3.delete(config, key) :: :ok | {:error, reason}` (a missing object is `:ok`)
  - `S3.public?(config, key) :: boolean` (GET without a signature answers 200)
  - `reason` is `:timeout | :network | {status, code}`, `code` from the XML `<Code>` or nil
  - `config`: `%{endpoint, bucket, access_key_id, secret_access_key, region}`; `S3.config() :: map | nil`

- [ ] **Step 1: Write the failing tests:**
  - "AWS's own GET example": host `examplebucket.s3.amazonaws.com`, `/test.txt`, `range: bytes=0-9`, 2013-05-24T00:00:00Z, us-east-1, key `AKIAIOSFODNN7EXAMPLE` with its documented secret → signature `f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41`.
  - "AWS's own PUT example": `/test%24file.text`, body "Welcome to Amazon S3." → `98ad721746da40c64f1a55b78f14c238d841ea1380cd77a1b5971af0ece108bd`.
  - Against a local HTTP server, as `sbi_client_test.exs` does (`allow_http: true`): method, path `/<bucket>/<key>`, body and content type sent; 200/204, 404, 403 with `<Code>SignatureDoesNotMatch</Code>`, a 301 and a closed connection give the results above; a server that never answers gives `:timeout`.
  - "an http endpoint is refused" without `allow_http`.
- [ ] **Step 2:** `mix test test/zahlungs/uploads` — Expected: FAIL, modules undefined.
- [ ] **Step 3:** Implement. Time limits: connect 5 s, get and head 10 s, put and delete 30 s. `autoredirect: false`.
- [ ] **Step 4:** Same command — Expected: PASS.
- [ ] **Step 5:** Commit `feat(penyimpanan-s3): a small signed S3 client`.

### Task 2: One door to stored files

**Files:**
- Create: `lib/zahlungs/uploads.ex`, `test/support/stub_s3.ex`, `test/zahlungs/uploads_test.exs`
- Modify: `config/runtime.exs`, `config/test.exs`

**Interfaces:**
- Consumes: Task 1's `S3`.
- Produces:
  - `Uploads.put(key, bytes) :: :ok | {:error, :storage}`
  - `Uploads.fetch(key) :: {:ok, path} | {:error, :not_found | :storage}`
  - `Uploads.delete(key) :: :ok`
  - `Uploads.path(key)`, `Uploads.dir()`, `Uploads.key?(text)` (the two shapes only)
  - `Uploads.settings(env_map) :: {:ok, nil | config} | {:error, message}`, used by `runtime.exs`
  - `config :zahlungs, Zahlungs.Uploads, s3: config | nil, client: S3`; `StubS3` (same functions, one table, `start/0`, `fail(action, reason)`, `requests/0`, `objects/0`)

- [ ] **Step 1: Write the failing tests:**
  - Without S3: put, fetch, delete on disk; the stub sees nothing.
  - With S3: put uploads then writes the copy; a failed upload is `:storage` and leaves no file; an unwritable folder after a good upload is `:ok` and logged.
  - fetch: the copy without asking S3; missing → downloaded once and kept; not there → `:not_found`; S3 down → `:storage`.
  - "no partial file": nothing but complete files under the key's name; eight fetches at once all get the whole file.
  - delete removes both; S3 failing is `:ok` and logged; no log line holds the secret.
  - settings: none → `nil`; all → config, region `us-east-1`, trailing slash dropped; blank or missing ones named, no value in the message; `http://` and an endpoint with a path refused.
- [ ] **Step 2:** `mix test test/zahlungs/uploads_test.exs` — Expected: FAIL.
- [ ] **Step 3:** Implement; write to `<path>.<random>.part`, then rename.
- [ ] **Step 4:** Same command — Expected: PASS.
- [ ] **Step 5:** Commit `feat(penyimpanan-s3): one door to stored files`.

### Task 3: Product photos

**Files:**
- Modify: `lib/zahlungs/catalog/photos.ex`, `lib/zahlungs/catalog.ex`, `lib/zahlungs_web/endpoint.ex`
- Test: `test/zahlungs/catalog/photos_test.exs`, `test/zahlungs/catalog_test.exs`, `test/zahlungs_web/controllers/uploads_test.exs`

**Interfaces:**
- Consumes: `Uploads`.
- Produces: `Photos.store/2` also `{:error, :storage}`; `Photos.fetch(address) :: {:ok, path} | {:error, :not_found | :storage}` (asks S3 only when a product has the address, any organization, soft-deleted too).

- [ ] **Step 1: Write the failing tests:** saving a product with S3 down → error on `:image_url` "Foto belum bisa disimpan. Coba lagi.", product unchanged, old photo still in both; a failed save after the upload removes the new object; replacing removes the old one. Endpoint: a photo only in S3 → 200 with type and `nosniff`; an unknown address → 404 and no S3 request; S3 down → 503 with `cache-control: no-store`; the existing tests unchanged.
- [ ] **Step 2:** Run the three files — Expected: the new tests FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Same — Expected: PASS.
- [ ] **Step 5:** Commit `feat(penyimpanan-s3): product photos`.

### Task 4: Transfer proofs

**Files:**
- Modify: `lib/zahlungs/topup_requests/proofs.ex`, `lib/zahlungs/topup_requests.ex`, `lib/zahlungs_web/controllers/topup_proof_controller.ex`, `lib/zahlungs_web/live/service_wallet_live.ex`
- Test: `test/zahlungs/topup_requests_test.exs`, `test/zahlungs_web/controllers/topup_proof_controller_test.exs`, `test/zahlungs_web/live/service_wallet_live_test.exs`

**Interfaces:**
- Consumes: `Uploads`.
- Produces: `TopupRequests.submit/4` and `proof/2` also `{:error, :storage}`.

- [ ] **Step 1: Write the failing tests:** submit uploads before its transaction and saves; S3 down → `:storage`, no request, popup keeps amount, account and photo with the message; refused inside the transaction (`:too_many`, `:not_active`) → the object is gone again; a full organization is refused before any upload. Proof only in S3 → shown to its admin and the operator, 404 for others with no S3 request; S3 down → 503, `private, no-store`, "Bukti belum bisa dibuka. Coba lagi."
- [ ] **Step 2:** Run the three files — Expected: the new tests FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Same — Expected: PASS.
- [ ] **Step 5:** Commit `feat(penyimpanan-s3): transfer proofs`.

### Task 5: Commands, docs and the whole suite

**Files:**
- Create: `lib/zahlungs/uploads/transfer.ex`, `test/zahlungs/uploads/transfer_test.exs`
- Modify: `lib/release.ex`, `docs/DEPLOYMENT.md`, `CLAUDE.md`

**Interfaces:**
- Produces: `Uploads.Transfer.check() :: {:ok, lines} | {:error, lines}`, `copy() :: {:ok | :error, %{copied, skipped, failed}}`; `Release.check_uploads/0`, `Release.copy_uploads/0` print them, start `:inets` and `:ssl` themselves, and exit 1 on failure.

- [ ] **Step 1: Write the failing tests:** check passes and leaves no object; each step's failure is named with its code; a public bucket fails with a warning; without settings it says S3 isn't configured. copy: uploads what is missing or of another size, skips the rest and every other file (`.part`, `.svg`), keeps the disk, counts failures and goes on; a second run copies nothing.
- [ ] **Step 2:** `mix test test/zahlungs/uploads/transfer_test.exs` — Expected: FAIL.
- [ ] **Step 3:** Implement.
- [ ] **Step 4:** Same — Expected: PASS.
- [ ] **Step 5:** Docs: the variables, the order of the steps on the server, the privacy warning, what turning S3 off means.
- [ ] **Step 6:** `mix format --check-formatted`, `mix credo`, `mix compile --force --warnings-as-errors`, then the full suite in its groups — Expected: clean, 0 failures.
- [ ] **Step 7:** Commit `feat(penyimpanan-s3): check the bucket and copy existing files`.
