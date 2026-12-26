defmodule ZahlungsWeb.TwoFactorController do
  @moduledoc """
  A user's own two-step login (`Zahlungs.Accounts.Mfa`): turn it on, make new
  recovery codes, turn it off. Reached from the profile, by an admin at
  `/users/two_factor` and by the platform operator at `/platform/two_factor`.

  A cashier isn't offered it; one who still has it (an admin made a cashier) can
  make new codes and turn it off.
  """
  use ZahlungsWeb, :controller

  alias Zahlungs.Accounts
  alias Zahlungs.Accounts.Mfa
  alias ZahlungsWeb.{TwoFactorHTML, UserAuth}

  plug :assign, page_title: "Verifikasi dua langkah"
  plug :require_two_factor_user
  plug :require_offered when action in [:start, :setup, :enable]
  # They show the secret or the recovery codes.
  plug :put_resp_header_no_store

  defp require_two_factor_user(conn, _opts) do
    user = conn.assigns.current_user
    if Mfa.offered?(user) or Mfa.enabled?(user), do: conn, else: to_profile(conn)
  end

  defp require_offered(conn, _opts),
    do: if(Mfa.offered?(conn.assigns.current_user), do: conn, else: to_profile(conn))

  defp put_resp_header_no_store(conn, _opts),
    do: put_resp_header(conn, "cache-control", "no-store")

  defp to_profile(conn),
    do: conn |> redirect(to: TwoFactorHTML.profile_path(conn.assigns.current_user)) |> halt()

  def show(conn, _params),
    do: render(conn, :show, left: TwoFactorHTML.codes_left(conn.assigns.current_user))

  def start(conn, params) do
    user = conn.assigns.current_user

    with :ok <- check_password(user, params),
         {:ok, _secret} <- Mfa.start_setup(user) do
      redirect(conn, to: TwoFactorHTML.address(user, "/setup"))
    else
      {:error, reason} -> refuse(conn, reason)
    end
  end

  def setup(conn, _params) do
    case Mfa.pending_setup(conn.assigns.current_user) do
      {:ok, secret} -> render(conn, :setup, secret: secret)
      {:error, reason} -> refuse(conn, reason)
    end
  end

  def enable(conn, params) do
    user = conn.assigns.current_user
    turn_on = fn -> Mfa.enable(user, params["totp"], get_session(conn, :user_token)) end

    case UserAuth.checking_code(user, turn_on) do
      {:ok, codes, ended_tokens} ->
        UserAuth.disconnect_sessions(ended_tokens)
        render(conn, :codes, codes: codes, new?: true)

      {:error, reason} when reason in [:no_setup, :already_enabled, :not_offered] ->
        refuse(conn, reason)

      {:error, reason} ->
        refuse(conn, reason, "/setup")
    end
  end

  def recovery_codes(conn, params) do
    user = conn.assigns.current_user

    with :ok <- check_both(user, params),
         {:ok, codes} <- Mfa.replace_recovery_codes(user) do
      render(conn, :codes, codes: codes, new?: false)
    else
      {:error, reason} -> refuse(conn, reason)
    end
  end

  def delete(conn, params) do
    user = conn.assigns.current_user

    with :ok <- check_both(user, params),
         {:ok, user} <- Mfa.disable(user) do
      conn
      |> put_flash(:info, "Verifikasi dua langkah dimatikan.")
      |> redirect(to: TwoFactorHTML.profile_path(user))
    else
      {:error, reason} -> refuse(conn, reason)
    end
  end

  # The password first: a wrong one uses up no code.
  defp check_both(user, params) do
    with :ok <- check_password(user, params),
         {:ok, _passed} <- UserAuth.checking_code(user, params["totp"]),
         do: :ok
  end

  defp check_password(user, params) do
    check = fn -> Accounts.check_password(user, params["current_password"]) end

    case UserAuth.checking_password(user, check) do
      {:ok, _user} -> :ok
      {:error, _changeset} -> {:error, :wrong_password}
      {:throttled, message} -> {:error, {:throttled, message}}
    end
  end

  defp refuse(conn, reason, page \\ "") do
    conn
    |> put_flash(:error, message(reason))
    |> redirect(to: TwoFactorHTML.address(conn.assigns.current_user, page))
  end

  defp message(:wrong_password), do: "Password salah."
  defp message(:no_setup), do: "Waktu pemasangan habis. Mulai lagi."
  defp message(:already_enabled), do: "Verifikasi dua langkah sudah aktif."
  defp message(:not_enabled), do: "Verifikasi dua langkah belum aktif."
  defp message(:not_offered), do: "Verifikasi dua langkah tidak tersedia untuk akun ini."
  defp message(reason), do: UserAuth.code_error(reason)
end
