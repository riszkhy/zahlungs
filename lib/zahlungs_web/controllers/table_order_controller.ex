defmodule ZahlungsWeb.TableOrderController do
  @moduledoc """
  The page a customer opens from a table's QR code (`/m/:token`, no login):
  the menu, their name, how many of each with its options and a note, and Kirim
  pesanan. A plain form without JavaScript (`ZahlungsWeb.TableOrderForm`), so
  the caller's address is known for `ZahlungsWeb.OrderThrottle`.
  """
  use ZahlungsWeb, :controller

  alias Zahlungs.{Tables, TableOrders}
  alias ZahlungsWeb.{ClientIp, OrderThrottle, TableOrderForm}

  def show(conn, %{"token" => token}) do
    case Tables.get_by_token(token) do
      {:ok, found} -> render_page(conn, found, %TableOrderForm{}, nil)
      {:error, :invalid} -> invalid(conn)
    end
  end

  def create(conn, %{"token" => token} = params) do
    case Tables.get_by_token(token) do
      {:ok, found} ->
        form = TableOrderForm.read(params)

        # "Tambah dengan pilihan lain" only draws the page again: no order, no
        # count.
        if params["more"],
          do: render_page(conn, found, TableOrderForm.more(form, params["more"]), nil),
          else: throttled(conn, token, found, form)

      {:error, :invalid} ->
        invalid(conn)
    end
  end

  defp throttled(conn, token, found, form) do
    # Per address and table: a shop's customers share one address on its Wi-Fi.
    if OrderThrottle.allow?({ClientIp.of(conn), token}) do
      place(conn, token, found, form)
    else
      conn
      |> put_status(429)
      |> render_page(found, form, "Terlalu banyak pesanan. Coba lagi sebentar lagi.")
    end
  end

  defp place(conn, token, found, form) do
    case TableOrders.place(token, form.name, TableOrderForm.lines(form)) do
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
        render_page(conn, found, form, message(reason))
    end
  end

  defp render_page(conn, %{table: table, store: store}, form, error) do
    open? = TableOrders.open?(store.id)

    conn
    |> put_root_layout(html: false)
    |> put_layout(html: false)
    |> render(:show,
      store: store,
      table: table,
      open?: open?,
      menu: if(open?, do: TableOrders.menu(store), else: []),
      offers: if(open?, do: TableOrders.spend_offers(store), else: []),
      form: form,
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

  defp message(:note_too_long),
    do: "Catatan paling banyak #{Zahlungs.MenuOptions.max_note()} huruf."

  defp message({:quantity_needed, name}),
    do: "Isi jumlah untuk #{name}, atau 0 bila tidak jadi."

  defp message({:options_missing, name, groups}),
    do: "Pilih #{Enum.join(groups, ", ")} untuk #{name}."

  defp message({:options_changed, name}), do: "Pilihan #{name} berubah. Periksa lagi."

  defp message(:too_many_waiting),
    do: "Meja ini masih punya 5 pesanan yang belum dibayar. Bayar dulu di kasir."
end
