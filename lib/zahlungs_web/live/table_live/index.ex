defmodule ZahlungsWeb.TableLive.Index do
  @moduledoc """
  The tables of a coffee store (`/admin/stores/:id/tables`, admin only): how
  many, their QR codes, a new code for one table, and a print page. Lowering
  the count and replacing a code both ask first: a printed code stops working.
  """
  use ZahlungsWeb, :live_view

  alias Zahlungs.{Stores, Tables}
  alias ZahlungsWeb.TableQr

  @not_coffee "Halaman meja hanya untuk cabang Kedai kopi. Ubah jenis usaha cabang di halaman Toko."

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    store = Stores.get_store!(id)

    {:ok,
     socket
     |> assign(
       page_title: "Meja #{store.name}",
       store: store,
       count_error: nil,
       lowering: nil,
       regenerating: nil
     )
     |> load()}
  end

  # Fewer tables than now: the popup names the ones that stop working first.
  @impl true
  def handle_event("save_count", %{"count" => count}, socket) do
    current = socket.assigns.store.table_count

    case Integer.parse(String.trim(count)) do
      {n, ""} when n >= 0 and n < current ->
        {:noreply, assign(socket, lowering: n, count_error: nil)}

      _ ->
        {:noreply, save_count(socket, count)}
    end
  end

  def handle_event("confirm_lower", _params, %{assigns: %{lowering: n}} = socket)
      when is_integer(n),
      do: {:noreply, socket |> assign(:lowering, nil) |> save_count(n)}

  def handle_event("confirm_lower", _params, socket), do: {:noreply, socket}

  def handle_event("cancel_lower", _params, socket),
    do: {:noreply, assign(socket, :lowering, nil)}

  def handle_event("ask_regenerate", %{"id" => id}, socket) do
    table = Enum.find(socket.assigns.tables, &("#{&1.id}" == "#{id}"))
    {:noreply, assign(socket, :regenerating, table)}
  end

  def handle_event("cancel_regenerate", _params, socket),
    do: {:noreply, assign(socket, :regenerating, nil)}

  def handle_event("confirm_regenerate", _params, %{assigns: %{regenerating: nil}} = socket),
    do: {:noreply, socket}

  def handle_event("confirm_regenerate", _params, socket) do
    table = socket.assigns.regenerating
    socket = assign(socket, :regenerating, nil)

    case Tables.regenerate(socket.assigns.current_user, table) do
      {:ok, table} ->
        {:noreply,
         socket
         |> load()
         |> put_flash(:info, "QR meja #{table.number} diganti. Cetak dan tempel QR yang baru.")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, message(reason))}
    end
  end

  defp save_count(socket, count) do
    case Tables.set_count(socket.assigns.current_user, socket.assigns.store, count) do
      {:ok, store} ->
        socket
        |> assign(store: store, count_error: nil)
        |> load()
        |> put_flash(:info, "#{store.table_count} meja aktif.")

      {:error, :invalid_count} ->
        assign(socket, :count_error, message(:invalid_count))

      {:error, reason} ->
        put_flash(socket, :error, message(reason))
    end
  end

  defp load(socket) do
    store = socket.assigns.store

    assign(socket,
      coffee?: Stores.business_type(store) == "coffee",
      tables: Tables.list(store)
    )
  end

  defp message(:invalid_count), do: "Jumlah meja harus 0 sampai 200."
  defp message(:not_coffee), do: @not_coffee
  defp message(:not_admin), do: "Hanya admin yang bisa mengatur meja."

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :not_coffee, @not_coffee)

    ~H"""
    <div class="md3 -m-6 rounded-xl bg-surface p-4 text-on-surface sm:p-6">
      <div class="mx-auto max-w-5xl space-y-4">
        <.md_button variant="text" navigate={~p"/admin/stores"} class="-ml-3">
          <:icon><.md_icon name="arrow_back" /></:icon>
          Kembali ke Toko
        </.md_button>

        <div class="flex flex-wrap items-center justify-between gap-3">
          <h1 class="text-title-lg">Meja · {@store.name}</h1>
          <div :if={@coffee? and @tables != []} class="flex flex-wrap gap-2">
          <.md_button variant="tonal" href={~p"/admin/stores/#{@store.id}/tables/pdf"}>
            Unduh PDF
          </.md_button>
          <.md_button
            variant="outlined"
            href={~p"/admin/stores/#{@store.id}/tables/print"}
            target="_blank"
            rel="noopener"
          >
            <:icon><.md_icon name="open_in_new" /></:icon>
            Cetak QR <span class="sr-only">(tab baru)</span>
          </.md_button>
          </div>
        </div>

        <p :if={not @coffee?} class="text-body-md text-on-surface-variant">{@not_coffee}</p>

        <.md_card :if={@coffee?} variant="outlined">
          <p class="mb-3 text-body-md text-on-surface-variant">
            0–200 meja. Pelanggan memindai QR di meja untuk memesan menu.
          </p>
          <form id="table-count" phx-submit="save_count" class="flex flex-wrap items-start gap-3">
            <.md_text_field
              id="table-count-input"
              name="count"
              type="number"
              label="Jumlah meja"
              value={@store.table_count}
              min="0"
              max="200"
              errors={List.wrap(@count_error)}
            />
            <.md_button type="submit" phx-disable-with="Menyimpan..." class="mt-2">Simpan</.md_button>
          </form>
        </.md_card>

        <p :if={@coffee? and @tables == []} class="text-body-md text-on-surface-variant">
          Belum ada meja. Isi jumlah meja lalu tekan Simpan untuk membuat QR tiap meja.
        </p>

        <div :if={@coffee?} class="grid grid-cols-2 gap-3 sm:grid-cols-3 lg:grid-cols-4">
          <.md_card
            :for={table <- @tables}
            variant="outlined"
            class="flex flex-col items-center gap-2 text-center"
          >
            <p class="text-title-md">Meja {table.number}</p>
            <div
              role="img"
              aria-label={"QR pesan Meja #{table.number}"}
              class="w-full max-w-40 rounded-md3-sm bg-white [&>svg]:h-auto [&>svg]:w-full"
            >
              {Phoenix.HTML.raw(TableQr.svg(table.token))}
            </div>
            <.md_button
              variant="text"
              type="button"
              phx-click={JS.push("ask_regenerate", value: %{id: table.id})}
              aria-label={"Ganti QR meja #{table.number}"}
              class="!text-error"
            >
              Ganti QR
            </.md_button>
          </.md_card>
        </div>
      </div>

      <.md_dialog :if={@lowering} id="lower-dialog" show on_cancel={JS.push("cancel_lower")}>
        <:title>Kurangi jumlah meja?</:title>
        <p class="mt-2 text-body-md">
          {lowering_text(@lowering, @store.table_count)}
        </p>
        <:actions>
          <.md_button variant="text" type="button" phx-click="cancel_lower">Batal</.md_button>
          <.md_button variant="danger" type="button" phx-click="confirm_lower">Kurangi meja</.md_button>
        </:actions>
      </.md_dialog>

      <.md_dialog
        :if={@regenerating}
        id="regenerate-dialog"
        show
        on_cancel={JS.push("cancel_regenerate")}
      >
        <:title>Ganti QR meja {@regenerating.number}?</:title>
        <p class="mt-2 text-body-md">
          QR yang sekarang terpasang di meja {@regenerating.number} langsung tidak berlaku.
          Pelanggan tidak bisa memesan dari meja itu sampai QR baru dicetak dan ditempel.
        </p>
        <:actions>
          <.md_button variant="text" type="button" phx-click="cancel_regenerate">Batal</.md_button>
          <.md_button variant="danger" type="button" phx-click="confirm_regenerate">
            Ganti QR
          </.md_button>
        </:actions>
      </.md_dialog>
    </div>
    """
  end

  defp lowering_text(n, current) do
    tables = if n + 1 == current, do: "Meja #{current}", else: "Meja #{n + 1}–#{current}"

    "#{tables} akan dinonaktifkan; QR-nya tidak bisa dipakai memesan sampai jumlah meja dinaikkan lagi."
  end
end
