# Verifikasi dua langkah (2FA) tahap 1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** An admin or the platform operator can turn on a second login step (authenticator app, or a one-time recovery code), and a right password alone then opens nothing of their account.

**Architecture:** `users.mfa_enabled_at` says it is on; `users_tokens.mfa_at` says a session passed the code. `Accounts.get_user_by_session_token/1` refuses a session without the second for a user with the first: one gate for every plug, LiveView and the remember-me cookie. Between password and code there is only a hashed 5-minute `"mfa_pending"` token under its own session key. `Accounts.Mfa` holds the rules; two plain controllers hold the pages.

**Tech Stack:** Elixir 1.18, Phoenix 1.8, Ecto on MariaDB. New dependency: `nimble_totp ~> 1.0`. QR: `eqrcode` (present).

**Spec:** `docs/superpowers/specs/2026-12-27-verifikasi-dua-langkah-design.md`

## Global Constraints

- An account without 2FA logs in exactly as today; every existing login test stays green, unchanged.
- When in doubt, refuse: an unreadable secret is never "2FA is off".
- No secret or code in a log, a URL, or as it is in the database.
- TOTP: SHA-1, 6 digits, 30 s, steps −1/0/+1; secret 160 bits (20 bytes). Pending login 5 minutes; unconfirmed setup 10 minutes; 10 recovery codes; 5 wrong codes per user per 15 minutes from any address.
- Offered to `admin` and `superadmin` (role from the database), never to a cashier.
- Queries on `users` pass `skip_org_id: true`: at the code step no organization is set yet.
- Texts in Indonesian, exactly as in the spec's table; code and commits in English. Made-up emails (`@example.com`, `@contoh.test`) only.
- Branch `feat/2fa`. Commits `type(2fa): subject` with the session's Co-Authored-By line. No merge or push without the user's word.
- The test database is shared: message the other session before a full run. Run single files otherwise.

## Review Focus

1. A code sent twice by a double tap: the second answer must not wipe the session the first one made (Task 3, `data-submit-once`, checked in the browser).
2. A param that isn't text (`totp[]=1`, no param at all): "Kode salah", not a 500 (Tasks 3 and 4).
3. A device remembered before 2FA was turned on: its cookie opens nothing, and it can log in again with password and code (Task 3).
4. Setup started again in another tab, then the first tab's code sent: refused, and 2FA stays off (Task 2).
5. Turning on, then logging in within the same 30 seconds with the same code: "Kode ini sudah dipakai. Tunggu kode berikutnya." and the next code works (Task 2).

## Files

| File | Holds |
| ---- | ----- |
| `lib/zahlungs/encryption.ex` | encrypt, decrypt, mac with keys derived from `secret_key_base` |
| `lib/zahlungs/accounts/mfa.ex` | the rules: setup, enable, verify, recovery codes, disable, pending login |
| `lib/zahlungs/accounts/user_totp.ex`, `user_recovery_code.ex` | schemas |
| `lib/zahlungs_web/controllers/user_session_code_controller.ex` + `_html` | the second login step |
| `lib/zahlungs_web/controllers/two_factor_controller.ex` + `_html` | turn on, new codes, turn off; the profile section |

---

### Task 1: Shared encryption

**Files:**
- Create: `lib/zahlungs/encryption.ex`, `test/zahlungs/encryption_test.exs`
- Modify: `lib/zahlungs/deposits/credentials.ex`

**Interfaces:**
- Produces: `Encryption.encrypt(binary, salt) :: binary`, `Encryption.decrypt(binary, salt) :: {:ok, binary} | :error`, `Encryption.mac(binary, salt) :: <<_::256>>` (HMAC-SHA256). Keys: `KeyGenerator.generate(secret_key_base, salt)` and, for signing, `salt <> " sign"`.

- [ ] **Step 1: Failing tests**
  - round trip; another salt → `:error`; a changed or non-encrypted value → `:error`; `mac/2` is stable, 32 bytes, and differs by salt.
  - what is stored today stays readable: a value made in the test with `MessageEncryptor.encrypt(Jason.encode!(%{"pin" => "123"}), key.("deposit credentials"), key.("deposit credentials sign"))`, where `key` derives from the endpoint's `secret_key_base` as `Credentials.key/1` does now → `Credentials.decrypt/1` gives `{:ok, %{"pin" => "123"}}`.
- [ ] **Step 2: Run** `mix test test/zahlungs/encryption_test.exs` — Expected: FAIL, `Zahlungs.Encryption` is undefined (the last test passes already: it guards the move).
- [ ] **Step 3: Implement**; `Credentials` keeps its two functions and JSON, and calls `Encryption` with salt `"deposit credentials"`.
- [ ] **Step 4: Run** that file, `test/zahlungs/deposits_test.exs` and `test/zahlungs/central_services_test.exs` — Expected: PASS.
- [ ] **Step 5: Commit** `refactor(2fa): one place derives keys and encrypts`.

---

### Task 2: The rules of the second step

**Files:**
- Modify: `mix.exs`, `mix.lock`, `lib/zahlungs/accounts.ex`, `lib/zahlungs/accounts/user.ex`, `lib/zahlungs/accounts/user_token.ex`, `test/support/fixtures/accounts_fixtures.ex`
- Create: `priv/repo/migrations/20261227100000_create_mfa.exs`, `lib/zahlungs/accounts/mfa.ex`, `lib/zahlungs/accounts/user_totp.ex`, `lib/zahlungs/accounts/user_recovery_code.ex`
- Test: `test/zahlungs/accounts/mfa_test.exs`

**Interfaces:**
- Consumes: `Encryption` (Task 1), salts `"mfa secret"` and `"mfa recovery"`.
- Produces, in `Zahlungs.Accounts.Mfa` (`now` = Unix seconds, default `System.os_time(:second)`):
  - `offered?(user) :: boolean` (admin or superadmin); `enabled?(user) :: boolean` (the struct's `mfa_enabled_at`)
  - `start_setup(user) :: {:ok, secret} | {:error, :not_offered | :already_enabled}`
  - `pending_setup(user, now) :: {:ok, secret} | {:error, :no_setup}`
  - `enable(user, code, session_token, now) :: {:ok, codes, ended_tokens} | {:error, :not_offered | :already_enabled | :no_setup | :invalid | :unreadable}`; `codes` are 10 strings `"XXXXX-XXXXX"`
  - `verify(user, code, now) :: {:ok, :totp} | {:ok, {:recovery, left}} | {:error, :invalid | :invalid_recovery | :reused | :unreadable | :not_enabled}`
  - `replace_recovery_codes(user) :: {:ok, codes} | {:error, :not_enabled}`; `recovery_codes_left(user) :: integer`
  - `disable(user, opts \\ []) :: {:ok, user} | {:error, :not_enabled}`; `end_sessions: true` deletes the user's tokens of every context too
  - `start_login(user) :: token`; `pending_login(token, now) :: user | nil`; `finish_login(token) :: {:ok, session_token} | :error`; `cancel_login(token) :: :ok`
- Produces, in `Accounts`: `generate_user_session_token(user, opts \\ [])` with `mfa: true`; `check_password(user, password) :: {:ok, user} | {:error, changeset}` (error on `:current_password`, so `UserAuth.checking_password/2` can count it).
- Produces, in fixtures: `mfa_fixture(user) :: %{user: user, secret: secret, codes: codes}` (2FA on, set up two minutes ago so the present code is unused), `totp(secret, now \\ os_time) :: "123456"`.

- [ ] **Step 1: Dependency.** `{:nimble_totp, "~> 1.0"}`, `mix deps.get` (Avast breaks Hex's TLS here: set `HEX_CACERTS_PATH` to a PEM of Windows' roots for that command, never turn verification off). Expected: only `nimble_totp` added to `mix.lock`.
- [ ] **Step 2: Failing tests** (`async: true`)
  - RFC 6238, secret `"12345678901234567890"`: a verify at 59, 1111111109, 1234567890, 2000000000 accepts `"287082"`, `"081804"`, `"005924"`, `"279037"`.
  - at one fixed `now`, the codes of `now - 30`, `now`, `now + 30` pass (each on its own user); of `now - 60`, `now + 60` → `:invalid`.
  - the same code twice → `:reused`; an earlier step after a later one → `:reused`; the code used to turn on → `:reused`, the next step's passes.
  - `"123 456"`-style spacing passes; `nil`, `%{}`, `""`, `"12345"` → `{:error, :invalid | :invalid_recovery}`, no raise.
  - recovery: 10 distinct codes matching `~r/^[2-9A-HJKMNP-Z]{5}-[2-9A-HJKMNP-Z]{5}$/`; one passes in lower case without the dash → `{:recovery, 9}`; again → `:invalid_recovery`; another user's code → `:invalid_recovery`; after `replace_recovery_codes/1` the old ones fail.
  - setup: `enable/4` with a wrong code → `:invalid` and `mfa_enabled_at` still nil; 601 s after the start → `:no_setup`; a second `start_setup/1` makes the first secret's code `:invalid`; a cashier → `:not_offered` even when the struct says `role: "admin"`; already on → `:already_enabled`, codes unchanged.
  - `enable/4` returns the user's other session tokens and deletes them; the given one stays and works; a `session_token` that isn't theirs → `{:error, :no_setup}` and nothing is changed.
  - storage: `secret` and `code_hash` columns contain neither the raw nor the Base32 secret nor any code; `inspect/1` of both structs shows neither.
  - a `secret` column overwritten with `"x"` → `verify/3` `:unreadable`.
  - pending login: gives the user within 300 s, nil at 301 s, nil for a deactivated user; the stored token isn't the one handed out; `finish_login/1` once `{:ok, _}`, twice `:error`; gone after `update_user_password/3`, `reset_user_password/2` and `set_user_active(user, false)`.
  - the gate: `get_user_by_session_token/1` for a user with 2FA is nil for a plain session, the user for one with `mfa: true` and for the one from `finish_login/1`, nil for the pending token.
  - `disable/2` clears `mfa_enabled_at`, secret and codes and keeps the session; with `end_sessions: true` no token is left; superadmin (no organization) works in every one of these.
- [ ] **Step 3: Run** `mix test test/zahlungs/accounts/mfa_test.exs` — Expected: FAIL, `Zahlungs.Accounts.Mfa` is undefined.
- [ ] **Step 4: Migration and schemas**
  - `users.mfa_enabled_at`, `users_tokens.mfa_at`: naive_datetime, null.
  - `user_totps`: `user_id` → delete_all, not null, unique; `secret` binary not null; `last_used_step` bigint null; timestamps.
  - `user_recovery_codes`: `user_id` → delete_all, not null; `code_hash` binary size 32 not null; `used_at` naive_datetime; timestamps without `updated_at`; unique `[user_id, code_hash]`.
  - Secret and hash fields `redact: true`.
- [ ] **Step 5: Implement**
  - Six ASCII digits after removing whitespace = TOTP; anything else is taken as a recovery code: upper case, whitespace and `-` removed, looked up by `Encryption.mac("#{user_id}:#{code}", "mfa recovery")`.
  - TOTP: compare `NimbleTOTP.verification_code(secret, time: now + 30 * d)` for `d` in 0, −1, 1 with `Plug.Crypto.secure_compare/2`; then one `UPDATE user_totps SET last_used_step = :step WHERE user_id = :id AND (last_used_step IS NULL OR last_used_step < :step)`; no row changed = `:reused`. A recovery code likewise: one `UPDATE … SET used_at` where `used_at IS NULL`.
  - Codes: 10 characters picked with `:crypto.rand_uniform/2` from `23456789ABCDEFGHJKMNPQRSTUVWXYZ`.
  - `start_setup`, `enable`, `replace_recovery_codes`, `disable` run in a transaction that first locks the `users` row (`FOR UPDATE`) and decides on what it reads there.
  - `start_setup` writes with `insert(on_conflict: {:replace, [:secret, :last_used_step, :inserted_at, :updated_at]})`, and old recovery codes are deleted only when there are some: on MariaDB a delete that finds nothing locks the gap, and two users at once would deadlock.
  - `finish_login/1`: in one transaction, read the user of the token, delete the token (exactly one row, else rollback) and insert the session with `mfa_at`.
  - The gate, in `UserToken.verify_session_token_query/1`: `where: is_nil(user.mfa_enabled_at) or not is_nil(token.mfa_at)`.
  - `:unreadable` is logged as an error with the user's id only.
- [ ] **Step 6: Run** the file and `test/zahlungs/accounts_test.exs` — Expected: PASS. Then `mix ecto.rollback --step 1 && mix ecto.migrate` with `MIX_ENV=test` — Expected: both succeed.
- [ ] **Step 7: Commit** `feat(2fa): secrets, codes and the session gate`.

---

### Task 3: Logging in with a code

**Files:**
- Create: `lib/zahlungs_web/controllers/user_session_code_controller.ex`, `user_session_code_html.ex`, `user_session_code_html/new.html.heex`
- Modify: `lib/zahlungs_web/controllers/user_auth.ex`, `user_session_controller.ex`, `user_settings_controller.ex`, `platform_password_controller.ex`, `lib/zahlungs_web/router.ex`, `config/config.exs`, `assets/js/app.js`, `test/support/conn_case.ex`
- Test: `test/zahlungs_web/controllers/user_session_code_controller_test.exs`, `test/zahlungs_web/two_factor_gate_test.exs`

**Interfaces:**
- Consumes: `Mfa.*`, `Accounts.generate_user_session_token/2`, `mfa_fixture/1`, `totp/1` (Task 2).
- Produces, in `UserAuth`:
  - `begin_code_step(conn, user, params)`: renews the browser session, keeps `:user_return_to`, puts `:mfa_login` = `%{"token", "remember_me", "latitude", "longitude", "accuracy"}` (only texts, each cut to 40 characters) and redirects to `/users/log_in/code`
  - `log_in_verified(conn, user, session_token, params)`: `log_in_user/3` with a token already made
  - `renew_login(conn, user)`: a new session after one's own password change, `mfa: true` when `conn.assigns.current_user` had 2FA (the gate let that session in, so it had passed)
  - `checking_code(user, code) :: Mfa.verify result | {:error, {:throttled, message}}`: key `{:mfa, user.id}`, counted before the check, reset on success, a refusal logged as a warning with the user's id
  - `code_error(reason) :: String.t()`: the spec's table
  - `allow_login(user) :: :ok | {:blocked, reason}` and `record_login(conn, user, params)`, moved from `UserSessionController`
- Produces, in `ConnCase`: `log_in_user(conn, user, opts \\ [])` passing `mfa: true` on.
- Routes, in the guest scope: `get`, `post`, `delete "/users/log_in/code"` → `UserSessionCodeController` `:new`, `:create`, `:delete`.

- [ ] **Step 1: Failing tests, the gate** (`two_factor_gate_test.exs`): for an admin and a superadmin with 2FA and a plain session, `/home`, `/users/settings`, `/admin/users`, `/platform/organizations` redirect to `/users/log_in`; `on_mount` `:ensure_authenticated`, `:ensure_admin`, `:ensure_platform_admin` halt; a signed remember-me cookie with a plain session opens nothing; the pending token as `:user_token` opens nothing; with `mfa: true` all their pages open.
- [ ] **Step 2: Failing tests, the login**
  - right password → redirect to `/users/log_in/code`; no `:user_token`, no remember-me cookie, no `user_logins` row; `/home` still redirects to the login.
  - then the right code → signed in, at the page first asked for; remember-me cookie set when ticked and only then; one `user_logins` row with the position from the first form.
  - each message of the spec's table, word for word; a recovery code → flash "Kode cadangan terpakai, sisa 9."; `totp[]=1` and no param → "Kode salah. Pastikan jam HP Anda otomatis."
  - `?cara=cadangan` shows the recovery field and a way back; the page is `cache-control: no-store`.
  - five wrong codes, some TOTP and some recovery, from different addresses and different pending logins → the sixth, right, is refused with "Terlalu banyak percobaan kode".
  - token inserted 301 s ago, or no token → login page, "Waktu habis. Silakan masuk lagi."; deactivated in between → the same; organization suspended in between → `UserAuth.block_message(:suspended)`, no session.
  - "Masuk dengan akun lain" (`DELETE`) → login page, and the old cookie's code step no longer works.
  - a user without 2FA never sees the page: `GET /users/log_in/code` → login page.
  - a device with a remember-me cookie from before 2FA logs in again with password and code and stays in.
  - changing one's own password with 2FA on, at `/users/settings` and at `/platform/profile`, stays signed in, and the new session has passed the gate.
  - logged output (`ExUnit.CaptureLog`, level debug) of a code step contains neither the code nor the recovery code.
- [ ] **Step 3: Run** both files — Expected: FAIL (the gate file's redirects pass already since Task 2; the login ones fail for want of the route).
- [ ] **Step 4: Implement.** `UserSessionController.create/2`: after `allow_login/1`, `Mfa.enabled?(user)` → `begin_code_step/3`, else as today. `create` of the code step: `pending_login` → `allow_login` → `checking_code` → `finish_login` → `record_login` → `log_in_verified`; a code step that fails keeps the pending login. `:filter_parameters` becomes `["password", "credentials", "totp", "recovery"]`; the fields are `totp` and `recovery`.
- [ ] **Step 5: The page,** in the `:session` layout like the login: heading "Verifikasi dua langkah", one field (autofocus, `autocomplete="one-time-code"`, `inputmode="numeric"` for the code), "Lanjut", "Pakai kode cadangan" / "Pakai kode dari aplikasi", "Masuk dengan akun lain". Both forms of this task and Task 4's carry `data-submit-once`; `app.js` drops a second `submit` of such a form and allows it again on `pageshow`.
- [ ] **Step 6: Run** both files and every `user_*`, `platform_password`, `attempt_limits`, `signup` controller test and `session_end_test.exs` — Expected: PASS, none of the existing ones edited.
- [ ] **Step 7: Commit** `feat(2fa): the login asks for a code`.

---

### Task 4: Turning it on and off

**Files:**
- Create: `lib/zahlungs_web/controllers/two_factor_controller.ex`, `two_factor_html.ex`, `two_factor_html/{show,setup,codes}.html.heex`
- Modify: `lib/zahlungs_web/router.ex`, `lib/zahlungs_web/controllers/user_settings_controller.ex`, `user_settings_html/edit.html.heex`, `lib/zahlungs_web/live/platform_live/profile.ex`
- Test: `test/zahlungs_web/controllers/two_factor_controller_test.exs`

**Interfaces:**
- Consumes: `Mfa.*`, `Accounts.check_password/2`, `UserAuth.checking_password/2`, `checking_code/2`, `code_error/1`, `disconnect_sessions/1`.
- Produces: `TwoFactorHTML.section/1` (attrs `user`, `left`), shown on both profile pages when `Mfa.offered?(user) or Mfa.enabled?(user)`; `TwoFactorHTML.path(user, rest \\ "")` → `/platform/two_factor…` for a superadmin, else `/users/two_factor…`.
- Routes, the same six in the authenticated scope (`/users/two_factor`) and in the platform scope (`/platform/two_factor`): `get ""` `:show`, `post "/setup"` `:start`, `get "/setup"` `:setup`, `post "/enable"` `:enable`, `post "/recovery_codes"` `:recovery_codes`, `delete ""` `:delete`.

- [ ] **Step 1: Failing tests** (admin and superadmin, each on their own address)
  - the round: `POST /setup` with the password → `/setup` shows an `<svg`, the Base32 secret in groups of 4, `no-store`; `POST /enable` with the right code → 200 with 10 codes, `no-store`; `/home` (or `/platform/profile`) still opens; a second session gets its `"disconnect"` broadcast and is refused.
  - a wrong password → "Password salah.", nothing stored; the sixth → "Terlalu banyak percobaan password".
  - a wrong code → back at `/setup` with "Kode salah. Pastikan jam HP Anda otomatis.", still off; wrong codes here and at the login share the limit of 5.
  - `GET /setup` without a fresh setup → `show`, "Waktu pemasangan habis. Mulai lagi."; sending `/enable` again (refresh) → `show`, no new codes.
  - `POST /recovery_codes` and `DELETE` need both the password and a code (a recovery code will do); wrong either way → nothing changes; after new codes the old ones fail; after `DELETE` a login needs only the password and other sessions stay.
  - a cashier: no section on `/users/settings`, and all six routes redirect there; one with 2FA still on (an admin made a cashier) sees the section, can make new codes and turn it off, and `POST /setup` refuses.
  - 3 codes left → the section says "Sisa 3 kode cadangan. Buat yang baru."; 4 left → it doesn't.
  - an admin at `/platform/two_factor` and a superadmin at `/users/two_factor` are redirected as on any other page there.
  - `totp[]=1`, no params → the wrong-code message.
- [ ] **Step 2: Run** the file — Expected: FAIL, no route.
- [ ] **Step 3: Implement.** Password first, then the code, so a wrong password spends no code. The QR is `NimbleTOTP.otpauth_uri("Zahlungs:" <> email, secret, issuer: "Zahlungs")` drawn by `EQRCode` in the page itself. After `enable`: `UserAuth.disconnect_sessions(ended_tokens)`.
- [ ] **Step 4: The pages,** MD3 components. `codes`: "Simpan kode ini sekarang. Kode tidak akan ditampilkan lagi.", the codes, "Salin semua" (the existing `zahlungs:copy` event, codes joined by newlines), "Cetak" (`window.print()`, menu and buttons hidden in print), "Sudah saya simpan" → the profile. `show`: status and date when on; password + "Kode 6 angka atau kode cadangan" for both forms; the turn-off button is red and says "Matikan verifikasi dua langkah"; a line: "Ganti HP? Matikan dulu, lalu nyalakan lagi dengan HP baru."
- [ ] **Step 5: Run** the file, `user_settings_controller_test.exs` and the platform profile's tests — Expected: PASS.
- [ ] **Step 6: Commit** `feat(2fa): turn it on, off, and make new recovery codes`.

---

### Task 5: Recovery on the server, and the docs

**Files:**
- Modify: `lib/release.ex`, `docs/DEPLOYMENT.md`, `CLAUDE.md`
- Test: `test/release_mfa_test.exs`

**Interfaces:**
- Consumes: `Mfa.disable(user, end_sessions: true)`, `UserAuth.closing_pages/2`.
- Produces: `Release.disable_mfa(email) :: :ok | :error`, for `bin/zahlungs rpc` (the running app has to close the open pages).

- [ ] **Step 1: Failing tests** (`capture_io`): an admin and a superadmin with 2FA → `:ok`, "Verifikasi dua langkah dimatikan untuk <email>.", no session or pending login left, `"disconnect"` broadcast, the password alone logs in; unknown email → `:error`, "Tidak ada akun dengan email itu."; 2FA already off → `:error`, "Verifikasi dua langkah memang tidak aktif.", sessions untouched.
- [ ] **Step 2: Run** `mix test test/release_mfa_test.exs` — Expected: FAIL, undefined function. **Step 3: Implement.** **Step 4: Run** — Expected: PASS.
- [ ] **Step 5: Docs.** `DEPLOYMENT.md`: the command with a made-up email, the call-back procedure, NTP (`timedatectl`), `SECRET_KEY_BASE` now also voids 2FA (section 8 and the variable's row), the install order from the spec. `CLAUDE.md`: the two tables in the list, a "Two-step login" point under Auth and roles (the gate, `mfa_pending`, `renew_login/2`, who is offered it, `Release.disable_mfa/1`).
- [ ] **Step 6: Commit** `feat(2fa): the server command that turns it off, and docs`.

---

## Final checks

- `mix compile --warnings-as-errors`, `mix format --check-formatted`, `mix credo` on the changed files, `mix sobelow` — Expected: nothing new. `mix deps.audit` and OSV for `nimble_totp` — Expected: no advisory.
- The full suite, after telling the other session — Expected: 0 failures. `barista_concurrency_test.exs` and `services_central_concurrency_test.exs` alone.
- In the browser, with a made-up account (ask the user before creating it in the dev database): turn on, log out, log in with a code, with a recovery code, a double click on "Lanjut", print view, turn off; at phone width too. The user scans the QR with a real phone.
- One fresh reviewer over the whole branch.
