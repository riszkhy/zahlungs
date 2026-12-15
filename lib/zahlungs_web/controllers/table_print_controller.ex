defmodule ZahlungsWeb.TablePrintController do
  use ZahlungsWeb, :controller

  alias Zahlungs.{Stores, Tables}

  @doc """
  A print-ready A4 page of a store's table QR codes (no app layout);
  `?meja=N` prints only that table, e.g. after Ganti QR.
  """
  def show(conn, %{"id" => id} = params) do
    store = Stores.get_store!(id)

    conn
    |> put_root_layout(html: false)
    |> put_layout(html: false)
    |> render(:show, store: store, tables: only(Tables.list(store), params["meja"]))
  end

  defp only(tables, nil), do: tables
  defp only(tables, number), do: Enum.filter(tables, &("#{&1.number}" == number))
end
