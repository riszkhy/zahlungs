defmodule ReleaseMfaTest do
  # Not async, like `Zahlungs.Accounts.MfaTest`.
  use ZahlungsWeb.ConnCase, async: false

  import ExUnit.CaptureIO
  import Zahlungs.AccountsFixtures

  alias Zahlungs.{Accounts, Repo}
  alias Zahlungs.Accounts.Mfa

  defp run(email) do
    with_io(fn -> Release.disable_mfa(email) end)
  end

  test "turns it off for an admin and for the operator, and signs them out" do
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")

    for user <- [admin, superadmin_fixture()] do
      %{user: user} = mfa_fixture(user)
      session = Accounts.generate_user_session_token(user, mfa: true)
      waiting = Mfa.start_login(user)
      topic = "users_sessions:#{Base.url_encode64(session)}"
      ZahlungsWeb.Endpoint.subscribe(topic)

      assert {:ok, said} = run(" #{user.email} ")
      assert said =~ "Verifikasi dua langkah dimatikan untuk #{user.email}."
      assert_received %{event: "disconnect", topic: ^topic}
      refute Accounts.get_user_by_session_token(session)
      refute Mfa.pending_login(waiting)

      login = %{"email" => user.email, "password" => valid_user_password()}
      assert build_conn() |> post("/users/log_in", %{"user" => login}) |> get_session(:user_token)
    end
  end

  test "says so when there is nothing to do, and does nothing" do
    user = user_fixture()
    session = Accounts.generate_user_session_token(user)

    assert {:error, said} = run(user.email)
    assert said =~ "Verifikasi dua langkah memang tidak aktif."
    assert Accounts.get_user_by_session_token(session)

    assert {:error, said} = run("tidak-ada@contoh.test")
    assert said =~ "Tidak ada akun dengan email itu."
    assert Repo.reload!(user, skip_org_id: true).active
  end
end
