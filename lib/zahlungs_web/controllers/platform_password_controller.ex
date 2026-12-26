defmodule ZahlungsWeb.PlatformPasswordController do
  @moduledoc """
  Changes the platform operator's password from their Profil
  (`ZahlungsWeb.PlatformLive.Profile`): every session ends, with the pages open
  in it, and this one starts anew.
  """
  use ZahlungsWeb, :controller

  alias Zahlungs.Accounts
  alias ZahlungsWeb.UserAuth

  def update(conn, params) do
    # Both keys always: a repeat that isn't sent is a wrong one.
    new = %{
      "password" => params["password"],
      "password_confirmation" => params["password_confirmation"]
    }

    user = conn.assigns.current_user

    change = fn ->
      UserAuth.closing_pages(user, fn ->
        Accounts.update_user_password(user, params["current_password"], new)
      end)
    end

    case UserAuth.checking_password(user, change) do
      {:throttled, message} ->
        conn |> put_flash(:error, message) |> redirect(to: ~p"/platform/profile")

      {:ok, user} ->
        conn
        |> put_flash(:info, "Password diganti. Perangkat lain perlu masuk lagi.")
        |> put_session(:user_return_to, ~p"/platform/profile")
        |> UserAuth.log_in_user(user)

      {:error, changeset} ->
        conn
        |> put_flash(:error, Enum.join(messages(changeset), " "))
        |> redirect(to: ~p"/platform/profile")
    end
  end

  defp messages(changeset) do
    for {field, message} <- [
          current_password: "Password lama salah.",
          password: "Password baru 12 sampai 72 karakter.",
          password_confirmation: "Ulangan password baru tidak sama."
        ],
        Keyword.has_key?(changeset.errors, field),
        do: message
  end
end
