defmodule ZahlungsWeb.AttemptLimitsTest do
  @moduledoc "What the public forms and the password checks count, and whose address they count it for."
  # Sets the trusted proxies, which every request reads.
  use ZahlungsWeb.ConnCase, async: false

  import Zahlungs.AccountsFixtures

  alias Zahlungs.Accounts

  setup do
    before = Application.get_env(:zahlungs, :trusted_proxies, [])
    Application.put_env(:zahlungs, :trusted_proxies, ["10.9.9.9"])
    on_exit(fn -> Application.put_env(:zahlungs, :trusted_proxies, before) end)
  end

  defp through_proxy(client) do
    %{build_conn() | remote_ip: {10, 9, 9, 9}} |> put_req_header("x-forwarded-for", client)
  end

  defp new_address do
    n = System.unique_integer([:positive])
    "10.#{rem(div(n, 65_536), 200)}.#{rem(div(n, 256), 256)}.#{rem(n, 256)}"
  end

  defp log_in(client, email, password) do
    client
    |> through_proxy()
    |> post("/users/log_in", %{"user" => %{"email" => email, "password" => password}})
  end

  test "someone else's failures behind the same proxy don't lock a user out" do
    user = user_fixture()
    attacker = new_address()
    owner = new_address()

    for _ <- 1..5, do: log_in(attacker, user.email, "salah")

    assert attacker |> log_in(user.email, valid_user_password()) |> html_response(200) =~
             "Terlalu banyak"

    done = log_in(owner, user.email, valid_user_password())
    assert get_session(done, :user_token)
    assert [%{ip: ^owner} | _] = Accounts.list_user_logins(user_id: user.id)
  end

  test "other spellings the database takes for the same email share its count" do
    user = user_fixture()
    client = new_address()

    for _ <- 1..5, do: log_in(client, String.replace(user.email, "user", "üser"), "salah")
    assert client |> log_in(user.email, "salah") |> html_response(200) =~ "Terlalu banyak"
  end

  test "sign-ups are rationed per client, not per proxy" do
    for _ <- 1..6 do
      response =
        new_address() |> through_proxy() |> post("/signup", %{"signup" => %{"email" => "x"}})

      refute html_response(response, 200) =~ "Terlalu banyak pendaftaran"
    end
  end

  test "the reset and confirmation forms stop after five requests" do
    for path <- ["/users/reset_password", "/users/confirm"] do
      client = new_address()
      ask = fn -> client |> through_proxy() |> post(path, %{"user" => %{"email" => "a@b.c"}}) end

      for _ <- 1..5, do: assert(Phoenix.Flash.get(ask.().assigns.flash, :info))
      assert Phoenix.Flash.get(ask.().assigns.flash, :error) =~ "Terlalu banyak permintaan"
    end
  end

  describe "guessing the current password from a signed-in page" do
    @new %{
      "password" => "sandi baru yang panjang",
      "password_confirmation" => "sandi baru yang panjang"
    }

    test "stops after five, for the password and email forms together", %{conn: conn} do
      user = user_fixture()
      conn = log_in_user(conn, user)

      send_form = fn action, password, attrs ->
        params = %{"action" => action, "current_password" => password, "user" => attrs}
        put(conn, "/users/settings", params)
      end

      for _ <- 1..3,
          do: assert(send_form.("update_password", "salah", @new) |> html_response(200))

      for _ <- 1..2 do
        assert send_form.("update_email", "salah", %{"email" => unique_user_email()})
               |> html_response(200)
      end

      refused = send_form.("update_password", valid_user_password(), @new)
      assert redirected_to(refused) == "/users/settings"
      assert Phoenix.Flash.get(refused.assigns.flash, :error) =~ "Terlalu banyak percobaan"

      refused = send_form.("update_email", valid_user_password(), %{"email" => "a@b.c"})
      assert Phoenix.Flash.get(refused.assigns.flash, :error) =~ "Terlalu banyak percobaan"
      assert Accounts.get_user_by_email_and_password(user.email, valid_user_password())
    end

    test "a right password with a mistake elsewhere isn't counted", %{conn: conn} do
      conn = log_in_user(conn, user_fixture())

      for _ <- 1..7 do
        params = %{
          "action" => "update_password",
          "current_password" => valid_user_password(),
          "user" => %{"password" => "pendek"}
        }

        assert conn |> put("/users/settings", params) |> html_response(200)
      end
    end

    test "stops the platform operator's form too", %{conn: conn} do
      operator = superadmin_fixture()
      conn = log_in_user(conn, operator)
      send_form = &put(conn, "/platform/profile/password", Map.put(@new, "current_password", &1))

      for _ <- 1..5 do
        assert Phoenix.Flash.get(send_form.("salah").assigns.flash, :error) =~
                 "Password lama salah"
      end

      refused = send_form.(valid_user_password())
      assert Phoenix.Flash.get(refused.assigns.flash, :error) =~ "Terlalu banyak percobaan"
      assert Accounts.get_user_by_email_and_password(operator.email, valid_user_password())
    end
  end
end
