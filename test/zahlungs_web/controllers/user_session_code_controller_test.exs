defmodule ZahlungsWeb.UserSessionCodeControllerTest do
  # Not async: these make several tokens each, and a test beside them that ends
  # all of a user's tokens locks the end of the index until it is over: deadlock.
  use ZahlungsWeb.ConnCase, async: false

  import Ecto.Query
  import ExUnit.CaptureLog
  import Zahlungs.AccountsFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{Accounts, Organizations, Repo}
  alias Zahlungs.Accounts.{Mfa, UserToken, UserTotp}
  alias ZahlungsWeb.UserAuth

  @cookie "_zahlungs_web_user_remember_me"
  @code_page "/users/log_in/code"
  @wrong "Kode salah. Pastikan jam HP Anda otomatis."
  @too_late "Waktu habis. Silakan masuk lagi."

  setup do
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    mfa_fixture(admin)
  end

  defp give_password(conn, user, more \\ %{}) do
    params = Map.merge(%{"email" => user.email, "password" => valid_user_password()}, more)
    post(conn, "/users/log_in", %{"user" => params})
  end

  defp flash(conn, kind), do: Phoenix.Flash.get(conn.assigns.flash, kind)

  defp assert_sent_back(conn, message) do
    assert redirected_to(conn) == "/users/log_in"
    assert flash(conn, :error) == message
    refute get_session(conn, :user_token)
  end

  defp wrong_code(secret) do
    now = System.os_time(:second)
    near = for offset <- -2..2, do: totp(secret, now + offset * 30)
    Enum.find(["000000", "000001", "000002", "000003", "000004", "000005"], &(&1 not in near))
  end

  test "the password alone leads to the code page and signs nobody in", %{conn: conn, user: user} do
    conn = give_password(conn, user, %{"remember_me" => "true"})

    assert redirected_to(conn) == @code_page
    refute get_session(conn, :user_token)
    refute conn.resp_cookies[@cookie]
    assert Accounts.list_user_logins(user_id: user.id) == []
    assert Accounts.list_session_tokens(user) == []
    assert conn |> get("/home") |> redirected_to() == "/users/log_in"
  end

  test "the code signs in, with what the first form said", %{conn: conn, user: user} = context do
    where = %{"latitude" => "-6.2", "longitude" => "106.8", "accuracy" => "12"}

    conn =
      conn
      |> get("/admin/users")
      |> give_password(user, Map.put(where, "remember_me", "true"))
      |> post(@code_page, %{"totp" => totp(context.secret)})

    assert redirected_to(conn) == "/admin/users"
    assert get_session(conn, :user_token) == conn.cookies[@cookie]
    assert get_session(conn, :live_socket_id)
    refute get_session(conn, :mfa_login)
    assert [%{latitude: -6.2, longitude: 106.8}] = Accounts.list_user_logins(user_id: user.id)
    assert conn |> get("/home") |> html_response(200)
  end

  test "no cookie when it wasn't asked for", %{conn: conn, user: user, secret: secret} do
    conn = conn |> give_password(user) |> post(@code_page, %{"totp" => totp(secret)})
    assert redirected_to(conn) == "/home"
    refute conn.resp_cookies[@cookie]
  end

  test "the platform operator lands on their own pages", %{conn: conn} do
    %{user: operator, secret: secret} = mfa_fixture(superadmin_fixture())
    conn = conn |> give_password(operator) |> post(@code_page, %{"totp" => totp(secret)})
    assert redirected_to(conn) == "/platform/organizations"
    assert conn |> get("/platform/profile") |> html_response(200)
  end

  test "the page", %{conn: conn, user: user} do
    conn = give_password(conn, user)
    page = get(conn, @code_page)
    html = html_response(page, 200)

    assert get_resp_header(page, "cache-control") == ["no-store"]
    assert html =~ "Verifikasi dua langkah"
    assert html =~ ~s(name="totp")
    assert html =~ ~s(autocomplete="one-time-code")
    assert html =~ "data-submit-once"
    assert html =~ "Masuk dengan akun lain"

    html = conn |> get(@code_page <> "?cara=cadangan") |> html_response(200)
    assert html =~ ~s(name="recovery")
    assert html =~ "Pakai kode dari aplikasi"
  end

  test "each mistake says what it is, and the login goes on waiting", context do
    %{conn: conn, user: user, secret: secret, codes: [code | _]} = context
    conn = give_password(conn, user)
    try_with = fn params -> conn |> post(@code_page, params) |> html_response(200) end

    assert try_with.(%{"totp" => wrong_code(secret)}) =~ @wrong
    for wrong <- [%{"totp" => ["1"]}, %{}], do: assert(try_with.(wrong) =~ @wrong)

    assert try_with.(%{"recovery" => "AAAAA-AAAAA"}) =~
             "Kode cadangan salah atau sudah dipakai."

    done = post(conn, @code_page, %{"recovery" => code})
    assert redirected_to(done) == "/home"
    assert flash(done, :info) == "Kode cadangan terpakai, sisa 9."
  end

  test "one digit or letter too few is named after its field", %{conn: conn, user: user} do
    conn = give_password(conn, user)
    try_with = fn params -> conn |> post(@code_page, params) |> html_response(200) end

    assert try_with.(%{"totp" => "12345"}) =~ @wrong
    assert try_with.(%{"recovery" => "abc"}) =~ "Kode cadangan salah atau sudah dipakai."
  end

  test "a code used before is refused by name", %{conn: conn, user: user, secret: secret} do
    code = totp(secret)
    conn |> give_password(user) |> post(@code_page, %{"totp" => code})
    html = build_conn() |> give_password(user) |> post(@code_page, %{"totp" => code})
    assert html_response(html, 200) =~ "Kode ini sudah dipakai. Tunggu kode berikutnya."
  end

  test "a secret that can't be read lets nobody in", %{conn: conn, user: user, secret: secret} do
    Repo.update_all(from(t in UserTotp, where: t.user_id == ^user.id), set: [secret: "x"])

    capture_log(fn ->
      conn = conn |> give_password(user) |> post(@code_page, %{"totp" => totp(secret)})

      assert html_response(conn, 200) =~
               "Verifikasi tidak bisa diperiksa. Hubungi pengelola Zahlungs."

      refute get_session(conn, :user_token)
    end)
  end

  test "five wrong codes of either kind, from anywhere, are the limit", context do
    %{user: user, secret: secret, codes: [code | _]} = context
    wrong = wrong_code(secret)

    for {params, n} <-
          Enum.with_index([
            %{"totp" => wrong},
            %{"recovery" => "AAAAA-AAAAA"},
            %{"totp" => wrong},
            %{"recovery" => "BBBBB-BBBBB"},
            %{"totp" => wrong}
          ]) do
      conn = %{build_conn() | remote_ip: {10, 1, 1, n + 1}}
      assert conn |> give_password(user) |> post(@code_page, params) |> html_response(200)
    end

    log =
      capture_log(fn ->
        for right <- [%{"totp" => totp(secret)}, %{"recovery" => code}] do
          conn = build_conn() |> give_password(user) |> post(@code_page, right)
          assert html_response(conn, 200) =~ "Terlalu banyak percobaan kode. Coba lagi dalam 15"
          refute get_session(conn, :user_token)
        end
      end)

    assert log =~ "user #{user.id}"
  end

  test "a login that waited too long starts over", %{conn: conn, user: user, secret: secret} do
    conn = give_password(conn, user)
    old = NaiveDateTime.add(NaiveDateTime.utc_now(:second), -302)

    Repo.update_all(from(t in UserToken, where: t.user_id == ^user.id), set: [inserted_at: old])

    conn |> get(@code_page) |> assert_sent_back(@too_late)
    conn |> post(@code_page, %{"totp" => totp(secret)}) |> assert_sent_back(@too_late)
  end

  test "turned off on another device in between: the password is enough again", context do
    %{conn: conn, user: user, secret: secret} = context
    waiting = give_password(conn, user)
    {:ok, _} = Mfa.disable(user)

    waiting |> post(@code_page, %{"totp" => totp(secret)}) |> assert_sent_back(@too_late)
    assert build_conn() |> give_password(user) |> redirected_to() == "/home"
  end

  test "without a login there is no code page", %{conn: conn, secret: secret} do
    conn |> get(@code_page) |> assert_sent_back(@too_late)
    conn |> post(@code_page, %{"totp" => totp(secret)}) |> assert_sent_back(@too_late)

    # A user without two-step login never comes near it.
    conn = give_password(conn, user_fixture())
    assert redirected_to(conn) == "/home"
  end

  test "deactivated or suspended in between", %{conn: conn, user: user, secret: secret} do
    waiting = give_password(conn, user)
    {:ok, user} = Accounts.set_user_active(user, false)
    waiting |> post(@code_page, %{"totp" => totp(secret)}) |> assert_sent_back(@too_late)

    {:ok, user} = Accounts.set_user_active(user, true)
    waiting = give_password(conn, user)
    {:ok, _} = Organizations.set_status(default_org(), "suspended", superadmin_fixture())

    waiting
    |> post(@code_page, %{"totp" => totp(secret)})
    |> assert_sent_back(UserAuth.block_message(:suspended))

    assert Accounts.list_session_tokens(user) == []
  end

  test "another account can be chosen", %{conn: conn, user: user, secret: secret} do
    waiting = give_password(conn, user)
    assert waiting |> delete(@code_page) |> redirected_to() == "/users/log_in"
    waiting |> post(@code_page, %{"totp" => totp(secret)}) |> assert_sent_back(@too_late)
  end

  test "a device remembered before it was turned on can log in again", %{conn: conn} do
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    remembered = give_password(conn, admin, %{"remember_me" => "true"})
    %{user: admin, secret: secret} = mfa_fixture(admin)

    assert remembered |> get("/home") |> redirected_to() == "/users/log_in"

    conn =
      remembered
      |> give_password(admin, %{"remember_me" => "true"})
      |> post(@code_page, %{"totp" => totp(secret)})

    assert conn |> get("/home") |> html_response(200)

    # The browser restarts: only the new cookie is left.
    fresh = put_req_cookie(build_conn(), @cookie, conn.resp_cookies[@cookie].value)
    assert fresh |> get("/home") |> html_response(200)
  end

  test "changing one's own password keeps one signed in", %{user: admin} do
    operator = mfa_fixture(superadmin_fixture()).user
    new = "sandi baru yang panjang"
    both = %{"password" => new, "password_confirmation" => new}

    settings = %{
      "action" => "update_password",
      "current_password" => valid_user_password(),
      "user" => both
    }

    for {user, path, params, page} <- [
          {admin, "/users/settings", settings, "/users/settings"},
          {operator, "/platform/profile/password",
           Map.put(both, "current_password", valid_user_password()), "/platform/profile"}
        ] do
      conn = build_conn() |> log_in_user(user, mfa: true) |> put(path, params)
      assert redirected_to(conn) == page
      assert conn |> get(page) |> html_response(200)
      assert Accounts.get_user_by_email_and_password(user.email, new)
    end
  end

  test "no code reaches the log", %{conn: conn, user: user, secret: secret, codes: [code | _]} do
    conn = give_password(conn, user)
    wrong = wrong_code(secret)

    log =
      capture_log([level: :debug], fn ->
        post(conn, @code_page, %{"totp" => wrong})
        post(conn, @code_page, %{"recovery" => code})
      end)

    refute log =~ ~s("#{wrong}")
    refute log =~ code

    assert Phoenix.Logger.filter_values(%{"totp" => "1", "recovery" => "2"}) ==
             %{"totp" => "[FILTERED]", "recovery" => "[FILTERED]"}
  end
end
