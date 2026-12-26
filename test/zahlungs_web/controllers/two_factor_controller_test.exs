defmodule ZahlungsWeb.TwoFactorControllerTest do
  # Not async, like `Zahlungs.Accounts.MfaTest`.
  use ZahlungsWeb.ConnCase, async: false

  import Zahlungs.AccountsFixtures

  alias Zahlungs.{Accounts, Repo}
  alias Zahlungs.Accounts.{Mfa, UserTotp}

  @wrong "Kode salah. Pastikan jam HP Anda otomatis."
  @actions [
    {:get, ""},
    {:post, "/setup"},
    {:get, "/setup"},
    {:post, "/enable"},
    {:post, "/recovery_codes"},
    {:delete, ""}
  ]

  defp admin_fixture do
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    admin
  end

  defp path(%{role: "superadmin"}), do: "/platform/two_factor"
  defp path(_user), do: "/users/two_factor"

  defp profile(%{role: "superadmin"}), do: "/platform/profile"
  defp profile(_user), do: "/users/settings"

  defp flash(conn, kind), do: Phoenix.Flash.get(conn.assigns.flash, kind)
  defp on?(user), do: Repo.reload!(user, skip_org_id: true).mfa_enabled_at != nil
  defp password, do: %{"current_password" => valid_user_password()}

  defp shown_codes(html),
    do: Regex.scan(~r/>\s*([2-9A-Z]{5}-[2-9A-Z]{5})\s*</, html, capture: :all_but_first)

  defp started(user) do
    conn = build_conn() |> log_in_user(user) |> post(path(user) <> "/setup", password())
    {:ok, secret} = Mfa.pending_setup(user)
    {conn, secret}
  end

  test "turning it on, from the password to the recovery codes" do
    for user <- [admin_fixture(), superadmin_fixture()] do
      other = Accounts.generate_user_session_token(user)
      topic = "users_sessions:#{Base.url_encode64(other)}"
      ZahlungsWeb.Endpoint.subscribe(topic)

      {conn, secret} = started(user)
      assert redirected_to(conn) == path(user) <> "/setup"
      refute on?(user)

      page = get(conn, path(user) <> "/setup")
      html = html_response(page, 200)
      assert get_resp_header(page, "cache-control") == ["no-store"]
      assert html =~ "<svg"

      [group | _] =
        secret |> Base.encode32(padding: false) |> String.split_at(4) |> Tuple.to_list()

      assert html =~ group

      page = post(conn, path(user) <> "/enable", %{"totp" => totp(secret)})
      html = html_response(page, 200)
      assert get_resp_header(page, "cache-control") == ["no-store"]
      assert length(shown_codes(html)) == 10
      assert html =~ "Kode tidak akan ditampilkan lagi"
      assert on?(user)

      assert_received %{event: "disconnect", topic: ^topic}
      refute Accounts.get_user_by_session_token(other)
      assert conn |> get(profile(user)) |> html_response(200) =~ "Aktif"

      # Sent again, as by a refresh: no new codes.
      again = post(conn, path(user) <> "/enable", %{"totp" => totp(secret)})
      assert redirected_to(again) == path(user)
      assert Mfa.recovery_codes_left(user) == 10
    end
  end

  test "needs the password, a few times at most" do
    user = admin_fixture()
    conn = log_in_user(build_conn(), user)
    start = &post(conn, "/users/two_factor/setup", &1)

    for params <- [%{"current_password" => "salah"}, %{}, %{"current_password" => ["x"]}] do
      refused = start.(params)
      assert redirected_to(refused) == "/users/two_factor"
      assert flash(refused, :error) == "Password salah."
    end

    for _ <- 1..2, do: start.(%{"current_password" => "salah"})
    assert flash(start.(password()), :error) =~ "Terlalu banyak percobaan password"
    refute Repo.get_by(UserTotp, user_id: user.id)
  end

  test "a wrong code leaves it off; five are the limit, at the login too" do
    user = admin_fixture()
    {conn, secret} = started(user)

    for params <- [
          %{"totp" => "12345"},
          %{"totp" => ["1"]},
          %{},
          %{"totp" => "x"},
          %{"totp" => ""}
        ] do
      refused = post(conn, "/users/two_factor/enable", params)
      assert redirected_to(refused) == "/users/two_factor/setup"
      assert flash(refused, :error) == @wrong
    end

    refused = post(conn, "/users/two_factor/enable", %{"totp" => totp(secret)})
    assert flash(refused, :error) =~ "Terlalu banyak percobaan kode"
    refute on?(user)

    # The same count holds at the login.
    %{user: user, codes: [code | _]} = mfa_fixture(user)
    login = %{"email" => user.email, "password" => valid_user_password()}
    waiting = post(build_conn(), "/users/log_in", %{"user" => login})

    assert waiting |> post("/users/log_in/code", %{"recovery" => code}) |> html_response(200) =~
             "Terlalu banyak percobaan kode"
  end

  test "a setup that wasn't started, or too long ago" do
    user = admin_fixture()
    conn = log_in_user(build_conn(), user)

    for refused <- [
          get(conn, "/users/two_factor/setup"),
          post(conn, "/users/two_factor/enable", %{"totp" => "123456"})
        ] do
      assert redirected_to(refused) == "/users/two_factor"
      assert flash(refused, :error) == "Waktu pemasangan habis. Mulai lagi."
    end
  end

  test "new recovery codes need password and code" do
    %{user: user, secret: secret, codes: [first, second | _]} = mfa_fixture(admin_fixture())
    conn = log_in_user(build_conn(), user, mfa: true)
    ask = &post(conn, "/users/two_factor/recovery_codes", &1)

    wrong = ask.(%{"current_password" => "salah", "totp" => first})
    assert flash(wrong, :error) == "Password salah."
    wrong = ask.(Map.put(password(), "totp", "12345"))
    assert flash(wrong, :error) == @wrong
    assert Mfa.recovery_codes_left(user) == 10

    page = ask.(Map.put(password(), "totp", totp(secret)))
    assert get_resp_header(page, "cache-control") == ["no-store"]
    assert [[new] | _] = codes = page |> html_response(200) |> shown_codes()
    assert length(codes) == 10
    assert Mfa.verify(user, second) == {:error, :invalid_recovery}
    assert Mfa.verify(user, new) == {:ok, {:recovery, 9}}
  end

  test "turning it off needs both too, and leaves the sessions" do
    for user <- [admin_fixture(), superadmin_fixture()] do
      %{user: user, codes: [code | _]} = mfa_fixture(user)
      other = Accounts.generate_user_session_token(user, mfa: true)
      conn = log_in_user(build_conn(), user, mfa: true)

      delete(conn, path(user), %{"totp" => code})
      delete(conn, path(user), password())
      assert on?(user)

      done = delete(conn, path(user), Map.put(password(), "totp", code))
      assert redirected_to(done) == profile(user)
      assert flash(done, :info) == "Verifikasi dua langkah dimatikan."
      refute on?(user)
      assert Accounts.get_user_by_session_token(other)

      login = %{"email" => user.email, "password" => valid_user_password()}
      assert build_conn() |> post("/users/log_in", %{"user" => login}) |> get_session(:user_token)
    end
  end

  test "a cashier isn't offered it" do
    conn = log_in_user(build_conn(), user_fixture())
    refute conn |> get("/users/settings") |> html_response(200) =~ "Verifikasi dua langkah"

    for {method, rest} <- @actions do
      refused =
        dispatch(conn, ZahlungsWeb.Endpoint, method, "/users/two_factor" <> rest, password())

      assert redirected_to(refused) == "/users/settings"
    end
  end

  test "an admin made a cashier keeps it, can turn it off, and not on again" do
    %{user: user, secret: secret, codes: [code | _]} = mfa_fixture(admin_fixture())
    {:ok, user} = Accounts.set_user_role(user, "cashier")
    conn = log_in_user(build_conn(), user, mfa: true)

    assert conn |> get("/users/settings") |> html_response(200) =~ "Verifikasi dua langkah"
    assert conn |> get("/users/two_factor") |> html_response(200) =~ "Matikan"

    page =
      post(conn, "/users/two_factor/recovery_codes", Map.put(password(), "totp", totp(secret)))

    [[new] | _] = page |> html_response(200) |> shown_codes()
    refute new == code
    delete(conn, "/users/two_factor", Map.put(password(), "totp", new))
    refute on?(user)

    assert conn |> post("/users/two_factor/setup", password()) |> redirected_to() ==
             "/users/settings"

    refute Repo.get_by(UserTotp, user_id: user.id)
  end

  test "both profiles say when few recovery codes are left" do
    for user <- [admin_fixture(), superadmin_fixture()] do
      %{user: user, codes: codes} = mfa_fixture(user)
      conn = log_in_user(build_conn(), user, mfa: true)
      {six, [seventh | _]} = Enum.split(codes, 6)

      for code <- six, do: {:ok, _} = Mfa.verify(user, code)
      refute conn |> get(profile(user)) |> html_response(200) =~ "Buat yang baru."

      {:ok, {:recovery, 3}} = Mfa.verify(user, seventh)

      assert conn |> get(profile(user)) |> html_response(200) =~
               "Sisa 3 kode cadangan. Buat yang baru."
    end
  end

  test "each at their own address only" do
    admin = log_in_user(build_conn(), admin_fixture())
    operator = log_in_user(build_conn(), superadmin_fixture())

    assert admin |> get("/platform/two_factor") |> redirected_to() == "/"
    assert operator |> get("/users/two_factor") |> redirected_to() == "/platform/organizations"
    assert build_conn() |> get("/users/two_factor") |> redirected_to() == "/users/log_in"
  end
end
