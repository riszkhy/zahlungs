defmodule ZahlungsWeb.UserSessionController do
  use ZahlungsWeb, :controller

  alias Zahlungs.Accounts
  alias Zahlungs.Accounts.Mfa
  alias ZahlungsWeb.{ClientIp, LoginThrottle, UserAuth}

  plug :put_page_title

  defp put_page_title(conn, _opts), do: assign(conn, :page_title, "Masuk")

  def new(conn, _params) do
    render(conn, :new, error_message: nil)
  end

  def create(conn, %{"user" => user_params}) do
    %{"email" => email, "password" => password} = user_params
    ip = ClientIp.of(conn)
    # The database takes some spellings for the same email (é for e): count them
    # under the account's own.
    account = with %{email: email} <- Accounts.get_user_by_email(email), do: email
    counted = account || email

    with :ok <- LoginThrottle.attempt_login(counted, ip),
         %{} = user <- Accounts.get_user_by_email_and_password(email, password),
         LoginThrottle.login_succeeded(counted, ip),
         :ok <- UserAuth.allow_login(user) do
      if Mfa.enabled?(user) do
        UserAuth.begin_code_step(conn, user, user_params)
      else
        UserAuth.record_login(conn, user, user_params)
        UserAuth.log_in_user(conn, user, user_params)
      end
    else
      {:error, seconds} ->
        render(conn, :new,
          error_message:
            "Terlalu banyak percobaan login. Coba lagi dalam #{LoginThrottle.minutes(seconds)} menit."
        )

      nil ->
        # In order to prevent user enumeration attacks, don't disclose whether the email is registered.
        render(conn, :new, error_message: "Email atau password salah")

      {:blocked, reason} ->
        render(conn, :new, error_message: UserAuth.block_message(reason))
    end
  end

  def delete(conn, _params) do
    conn
    |> put_flash(:info, "Logged out successfully.")
    |> UserAuth.log_out_user()
  end
end
