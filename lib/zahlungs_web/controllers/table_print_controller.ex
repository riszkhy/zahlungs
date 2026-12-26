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

  @doc """
  The same QR codes as an A4 PDF download (`ZahlungsWeb.TablePdf`), named after
  the store (and the table with `?meja=N`).
  """
  def pdf(conn, %{"id" => id} = params) do
    store = Stores.get_store!(id)
    tables = only(Tables.list(store), params["meja"])
    suffix = if params["meja"], do: "-#{params["meja"] |> slug()}", else: ""

    send_download(
      conn,
      {:binary, IO.iodata_to_binary(ZahlungsWeb.TablePdf.render(store.name, tables))},
      filename: "qr-meja-#{slug(store.name)}#{suffix}.pdf",
      content_type: "application/pdf"
    )
  end

  defp slug(text) do
    text
    |> String.downcase()
    |> String.replace(~r/[^a-z0-9]+/, "-")
    |> String.trim("-")
    |> case do
      "" -> "toko"
      slug -> slug
    end
  end

  defp only(tables, nil), do: tables
  defp only(tables, number), do: Enum.filter(tables, &("#{&1.number}" == number))
end
