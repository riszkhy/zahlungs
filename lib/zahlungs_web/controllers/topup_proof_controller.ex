defmodule ZahlungsWeb.TopupProofController do
  @moduledoc """
  The proof of a top-up request, for an admin of its organization
  (`/admin/service-balance/requests/:id/proof`) and the platform operator
  (`/platform/balance-requests/:id/proof`). It shows names and account
  numbers: no cache may keep it, and anyone else gets a 404.
  """
  use ZahlungsWeb, :controller

  alias Zahlungs.TopupRequests

  def show(conn, %{"id" => id}) do
    case TopupRequests.proof(conn.assigns.current_user, id) do
      {:ok, path, content_type} ->
        conn
        |> put_resp_header("cache-control", "private, no-store")
        |> put_resp_header("x-content-type-options", "nosniff")
        |> put_resp_content_type(content_type, nil)
        |> send_file(200, path)

      {:error, :not_found} ->
        conn |> put_status(404) |> text("Not found")

      # It is there, S3 just doesn't answer.
      {:error, :storage} ->
        conn
        |> put_resp_header("cache-control", "private, no-store")
        |> put_status(503)
        |> text("Bukti belum bisa dibuka. Coba lagi.")
    end
  end
end
