defmodule ZahlungsWeb.UserSettingsController do
  use ZahlungsWeb, :controller

  alias Zahlungs.Accounts
  alias ZahlungsWeb.{TwoFactorHTML, UserAuth}

  plug :assign_email_and_password_changesets
  plug :assign_recovery_codes_left

  def edit(conn, _params) do
    render(conn, :edit)
  end

  def update(conn, %{"action" => "update_name"} = params) do
    %{"user" => user_params} = params
    user = conn.assigns.current_user

    case Accounts.update_user_name(user, user_params) do
      {:ok, _user} ->
        conn
        |> put_flash(:info, "Name updated successfully.")
        |> redirect(to: ~p"/users/settings")

      {:error, changeset} ->
        render(conn, :edit, name_changeset: changeset)
    end
  end

  def update(conn, %{"action" => "update_email"} = params) do
    %{"current_password" => password, "user" => user_params} = params
    user = conn.assigns.current_user

    change = fn -> Accounts.apply_user_email(user, password, user_params) end

    case UserAuth.checking_password(user, change) do
      {:throttled, message} ->
        conn |> put_flash(:error, message) |> redirect(to: ~p"/users/settings")

      {:ok, applied_user} ->
        Accounts.deliver_update_email_instructions(
          applied_user,
          user.email,
          &url(~p"/users/settings/confirm_email/#{&1}")
        )

        conn
        |> put_flash(
          :info,
          "A link to confirm your email change has been sent to the new address."
        )
        |> redirect(to: ~p"/users/settings")

      {:error, changeset} ->
        render(conn, :edit, email_changeset: changeset)
    end
  end

  def update(conn, %{"action" => "update_password"} = params) do
    %{"current_password" => password, "user" => user_params} = params
    user = conn.assigns.current_user

    change = fn ->
      UserAuth.closing_pages(user, fn ->
        Accounts.update_user_password(user, password, user_params)
      end)
    end

    case UserAuth.checking_password(user, change) do
      {:throttled, message} ->
        conn |> put_flash(:error, message) |> redirect(to: ~p"/users/settings")

      {:ok, user} ->
        conn
        |> put_flash(:info, "Password updated successfully.")
        |> put_session(:user_return_to, ~p"/users/settings")
        |> UserAuth.renew_login(user)

      {:error, changeset} ->
        render(conn, :edit, password_changeset: changeset)
    end
  end

  def confirm_email(conn, %{"token" => token}) do
    case Accounts.update_user_email(conn.assigns.current_user, token) do
      :ok ->
        conn
        |> put_flash(:info, "Email changed successfully.")
        |> redirect(to: ~p"/users/settings")

      :error ->
        conn
        |> put_flash(:error, "Email change link is invalid or it has expired.")
        |> redirect(to: ~p"/users/settings")
    end
  end

  defp assign_recovery_codes_left(conn, _opts),
    do: assign(conn, :codes_left, TwoFactorHTML.codes_left(conn.assigns.current_user))

  defp assign_email_and_password_changesets(conn, _opts) do
    user = conn.assigns.current_user

    conn
    |> assign(:name_changeset, Accounts.change_user_name(user))
    |> assign(:email_changeset, Accounts.change_user_email(user))
    |> assign(:password_changeset, Accounts.change_user_password(user))
  end
end
