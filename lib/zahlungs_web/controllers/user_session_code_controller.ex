defmodule ZahlungsWeb.UserSessionCodeController do
  @moduledoc """
  The second login step of a user with two-step login on: the code from their
  authenticator app, or a recovery code (`?cara=cadangan`). The first step
  (`ZahlungsWeb.UserSessionController`) left a pending login in the session.
  """
  use ZahlungsWeb, :controller

  alias Zahlungs.Accounts.Mfa
  alias ZahlungsWeb.UserAuth

  plug :put_page_title
  plug :fetch_pending_login when action in [:new, :create]

  defp put_page_title(conn, _opts), do: assign(conn, :page_title, "Verifikasi dua langkah")

  defp fetch_pending_login(conn, _opts) do
    login = get_session(conn, :mfa_login) || %{}

    if user = Mfa.pending_login(login["token"]),
      do: assign(conn, :pending, %{user: user, login: login}),
      else: too_late(conn)
  end

  def new(conn, params), do: page(conn, params["cara"] == "cadangan", nil)

  def create(conn, params) do
    %{user: user, login: login} = conn.assigns.pending
    recovery? = Map.has_key?(params, "recovery")
    code = if recovery?, do: params["recovery"], else: params["totp"]

    # The account may have been blocked since the password was given.
    with :ok <- UserAuth.allow_login(user),
         {:ok, passed} <- UserAuth.checking_code(user, code),
         {:ok, session_token} <- Mfa.finish_login(login["token"]) do
      UserAuth.record_login(conn, user, login)

      conn
      |> tell_what_is_left(passed)
      |> UserAuth.log_in_verified(user, session_token, login)
    else
      {:blocked, reason} -> conn |> drop() |> to_login(UserAuth.block_message(reason))
      # Turned off on another device meanwhile: the password is enough again.
      {:error, :not_enabled} -> conn |> drop() |> too_late()
      {:error, reason} -> page(conn, recovery?, error(reason, recovery?))
      :error -> too_late(conn)
    end
  end

  def delete(conn, _params), do: conn |> drop() |> redirect(to: ~p"/users/log_in")

  defp page(conn, recovery?, error) do
    conn
    |> put_resp_header("cache-control", "no-store")
    |> render(:new, recovery?: recovery?, error_message: error)
  end

  # Too short for either kind: say what is wrong with the one asked for.
  defp error(:invalid, true), do: UserAuth.code_error(:invalid_recovery)
  defp error(reason, _recovery?), do: UserAuth.code_error(reason)

  defp tell_what_is_left(conn, {:recovery, left}),
    do: put_flash(conn, :info, "Kode cadangan terpakai, sisa #{left}.")

  defp tell_what_is_left(conn, :totp), do: conn

  defp too_late(conn),
    do: conn |> delete_session(:mfa_login) |> to_login("Waktu habis. Silakan masuk lagi.")

  defp drop(conn) do
    Mfa.cancel_login((get_session(conn, :mfa_login) || %{})["token"])
    delete_session(conn, :mfa_login)
  end

  defp to_login(conn, message),
    do: conn |> put_flash(:error, message) |> redirect(to: ~p"/users/log_in") |> halt()
end
