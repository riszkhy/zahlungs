defmodule ZahlungsWeb.UserResetPasswordController do
  use ZahlungsWeb, :controller

  alias Zahlungs.Accounts
  alias ZahlungsWeb.{ClientIp, LoginThrottle, UserAuth}

  plug :put_page_title
  plug :limit_requests when action == :create
  plug :get_user_by_reset_password_token when action in [:edit, :update]

  defp put_page_title(conn, _opts) do
    case action_name(conn) do
      action when action in [:edit, :update] -> assign(conn, :page_title, "Reset password")
      _request -> assign(conn, :page_title, "Lupa password")
    end
  end

  def new(conn, _params) do
    render(conn, :new)
  end

  def create(conn, %{"user" => %{"email" => email}}) do
    if user = Accounts.get_user_by_email(email) do
      Accounts.deliver_user_reset_password_instructions(
        user,
        &url(~p"/users/reset_password/#{&1}")
      )
    end

    # In order to prevent user enumeration attacks, regardless of the outcome, show an impartial success/error message.
    conn
    |> put_flash(
      :info,
      "If your email is in our system, you will receive instructions to reset your password shortly."
    )
    |> redirect(to: "/")
  end

  def edit(conn, _params) do
    render(conn, :edit, changeset: Accounts.change_user_password(conn.assigns.user))
  end

  # Do not log in the user after reset password to avoid a
  # leaked token giving the user access to the account.
  def update(conn, %{"user" => user_params}) do
    user = conn.assigns.user

    case UserAuth.closing_pages(user, fn -> Accounts.reset_user_password(user, user_params) end) do
      {:ok, _} ->
        conn
        |> put_flash(:info, "Password reset successfully.")
        |> redirect(to: ~p"/users/log_in")

      {:error, changeset} ->
        render(conn, :edit, changeset: changeset)
    end
  end

  # Each one writes a token and a mail, and anybody may ask.
  defp limit_requests(conn, _opts) do
    case LoginThrottle.attempt({:reset_password, ClientIp.of(conn)}) do
      :ok -> conn
      {:error, seconds} -> UserAuth.too_many_requests(conn, seconds, ~p"/users/log_in")
    end
  end

  defp get_user_by_reset_password_token(conn, _opts) do
    %{"token" => token} = conn.params

    if user = Accounts.get_user_by_reset_password_token(token) do
      conn |> assign(:user, user) |> assign(:token, token)
    else
      conn
      |> put_flash(:error, "Reset password link is invalid or it has expired.")
      |> redirect(to: "/")
      |> halt()
    end
  end
end
