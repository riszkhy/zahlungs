defmodule ZahlungsWeb.TableOrderController do
  @moduledoc """
  The page a customer opens from a table's QR code (`/m/:token`, no login):
  the menu, their name, how many of each, and Kirim pesanan. A plain form, so
  the caller's address is known for `ZahlungsWeb.OrderThrottle`.
  """
  use ZahlungsWeb, :controller

  alias Zahlungs.{Tables, TableOrders}
  alias ZahlungsWeb.{ClientIp, OrderThrottle}

  def show(conn, %{"token" => token}) do
    case Tables.get_by_token(token) do
      {:ok, found} -> render_page(conn, found, %{"name" => "", "items" => %{}}, nil)
      {:error, :invalid} -> invalid(conn)
    end
  end

  def create(conn, %{"token" => token} = params) do
    case Tables.get_by_token(token) do
      {:ok, found} ->
        typed = %{"name" => params["name"] || "", "items" => items(params)}
        throttled(conn, token, found, typed)

      {:error, :invalid} ->
        invalid(conn)
    end
  end

  defp throttled(conn, token, found, typed) do
    # Per address and table: a shop's customers share one address on its Wi-Fi.
    if OrderThrottle.allow?({ClientIp.of(conn), token}) do
      place(conn, token, found, typed)
    else
      conn
      |> put_status(429)
      |> render_page(found, typed, "Terlalu banyak pesanan. Coba lagi sebentar lagi.")
    end
  end

  defp place(conn, token, found, typed) do
    case TableOrders.place(token, typed["name"], typed["items"]) do
      {:ok, order} ->
        conn
        |> put_flash(
          :info,
          "Pesanan terkirim. Silakan bayar di kasir: sebut nama #{order.customer_name}, meja #{order.table_number}."
        )
        |> redirect(to: ~p"/m/#{token}")

      {:error, :invalid} ->
        invalid(conn)

      {:error, reason} ->
        render_page(conn, found, typed, message(reason))
    end
  end

  defp items(%{"items" => items}) when is_map(items), do: items
  defp items(_params), do: %{}

  defp render_page(conn, %{table: table, store: store}, typed, error) do
    open? = TableOrders.open?(store.id)

    conn
    |> put_root_layout(html: false)
    |> put_layout(html: false)
    |> render(:show,
      store: store,
      table: table,
      open?: open?,
      menu: if(open?, do: TableOrders.menu(store), else: []),
      typed: typed,
      error: error
    )
  end

  defp invalid(conn) do
    conn
    |> put_status(404)
    |> put_root_layout(html: false)
    |> put_layout(html: false)
    |> render(:invalid)
  end

  defp message(:closed), do: "Kedai sedang tutup"
  defp message(:empty), do: "Pilih minimal satu menu."
  defp message(:name_required), do: "Isi nama Anda (paling banyak 40 huruf)."
  defp message(:invalid_quantity), do: "Jumlah per menu 1-20."
  defp message(:too_many_lines), do: "Paling banyak 20 menu dalam satu pesanan."
  defp message(:not_on_menu), do: "Ada menu yang sudah tidak tersedia. Periksa lagi."

  defp message(:too_many_waiting),
    do: "Meja ini masih punya 5 pesanan yang belum dibayar. Bayar dulu di kasir."
end
