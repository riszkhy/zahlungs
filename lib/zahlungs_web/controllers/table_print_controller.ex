defmodule ZahlungsWeb.TablePrintController do
  use ZahlungsWeb, :controller

  alias Zahlungs.{Stores, Tables}

  @doc "A print-ready page of a store's table QR codes (no app layout)."
  def show(conn, %{"id" => id}) do
    store = Stores.get_store!(id)

    conn
    |> put_root_layout(html: false)
    |> put_layout(html: false)
    |> render(:show, store: store, tables: Tables.list(store))
  end
end
