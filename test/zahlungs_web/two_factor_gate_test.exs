defmodule ZahlungsWeb.TwoFactorGateTest do
  @moduledoc "With two-step login on, a session made with the password alone opens nothing."
  # Not async: these make several tokens each, and a test beside them that ends
  # all of a user's tokens locks the end of the index until it is over: deadlock.
  use ZahlungsWeb.ConnCase, async: false

  import Zahlungs.AccountsFixtures

  alias Zahlungs.Accounts
  alias Zahlungs.Accounts.Mfa
  alias ZahlungsWeb.UserAuth

  @cookie "_zahlungs_web_user_remember_me"

  setup do
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")

    %{
      admin: mfa_fixture(admin).user,
      operator: mfa_fixture(superadmin_fixture()).user
    }
  end

  defp pages(%{role: "admin"}), do: ["/home", "/users/settings", "/admin/users"]
  defp pages(_operator), do: ["/platform/organizations", "/platform/profile"]

  defp hooks(%{role: "admin"}), do: [:ensure_authenticated, :ensure_admin]
  defp hooks(_operator), do: [:ensure_platform_admin]

  defp mount(hook, token) do
    socket = %Phoenix.LiveView.Socket{
      endpoint: ZahlungsWeb.Endpoint,
      assigns: %{__changed__: %{}, flash: %{}}
    }

    {answer, _socket} = UserAuth.on_mount(hook, %{}, %{"user_token" => token}, socket)
    answer
  end

  test "neither the password alone nor a pending login is a session", context do
    for user <- [context.admin, context.operator],
        token <- [Accounts.generate_user_session_token(user), Mfa.start_login(user)] do
      for page <- pages(user) do
        conn = build_conn() |> init_test_session(user_token: token) |> get(page)
        assert redirected_to(conn) == "/users/log_in"
      end

      for hook <- hooks(user), do: assert(mount(hook, token) == :halt)
    end
  end

  test "nor from the remember me cookie", %{admin: admin} do
    token = Accounts.generate_user_session_token(admin)

    signed =
      build_conn()
      |> Map.replace!(:secret_key_base, ZahlungsWeb.Endpoint.config(:secret_key_base))
      |> put_resp_cookie(@cookie, token, sign: true)

    conn = build_conn() |> put_req_cookie(@cookie, signed.resp_cookies[@cookie].value)
    assert conn |> get("/home") |> redirected_to() == "/users/log_in"
  end

  test "one that passed the code opens them", context do
    for user <- [context.admin, context.operator] do
      token = Accounts.generate_user_session_token(user, mfa: true)

      for page <- pages(user) do
        assert build_conn()
               |> init_test_session(user_token: token)
               |> get(page)
               |> html_response(200)
      end

      for hook <- hooks(user), do: assert(mount(hook, token) == :cont)
    end
  end
end
