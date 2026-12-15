defmodule ZahlungsWeb.TableLive.Index do
  @moduledoc """
  The tables of a coffee store (`/admin/stores/:id/tables`, admin only): how
  many, their QR codes, a new code for one table, and a print page.
  """
  use ZahlungsWeb, :live_view

  alias Zahlungs.{Stores, Tables}
  alias ZahlungsWeb.TableQr

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    store = Stores.get_store!(id)

    {:ok,
     socket
     |> assign(page_title: "Meja #{store.name}", store: store)
     |> load()}
  end

  @impl true
  def handle_event("save_count", %{"count" => count}, socket) do
    case Tables.set_count(socket.assigns.current_user, socket.assigns.store, count) do
      {:ok, store} ->
        {:noreply,
         socket |> assign(:store, store) |> load() |> put_flash(:info, "Jumlah meja disimpan.")}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, message(reason))}
    end
  end

  def handle_event("regenerate", %{"id" => id}, socket) do
    with %{} = table <- Enum.find(socket.assigns.tables, &("#{&1.id}" == "#{id}")),
         {:ok, table} <- Tables.regenerate(socket.assigns.current_user, table) do
      {:noreply, socket |> load() |> put_flash(:info, "QR meja #{table.number} diganti.")}
    else
      nil -> {:noreply, load(socket)}
      {:error, reason} -> {:noreply, put_flash(socket, :error, message(reason))}
    end
  end

  defp load(socket) do
    store = socket.assigns.store

    assign(socket,
      coffee?: Stores.business_type(store) == "coffee",
      tables: Tables.list(store)
    )
  end

  defp message(:invalid_count), do: "Jumlah meja 0-200."
  defp message(:not_coffee), do: "Hanya untuk cabang kedai kopi."
  defp message(:not_admin), do: "Hanya admin yang bisa mengatur meja."

  @impl true
  def render(assigns) do
    ~H"""
    <div class="mx-auto max-w-5xl space-y-6 p-4">
      <div class="flex flex-wrap items-center justify-between gap-3">
        <div>
          <.link navigate={~p"/admin/stores"} class="text-body-sm text-on-surface-variant">
            ← Toko
          </.link>
          <h1 class="text-title-lg text-on-surface">Meja · {@store.name}</h1>
        </div>
        <.md_button
          :if={@coffee? and @tables != []}
          variant="outlined"
          href={~p"/admin/stores/#{@store.id}/tables/print"}
          target="_blank"
        >
          Cetak QR
        </.md_button>
      </div>

      <p :if={not @coffee?} class="text-body-md text-on-surface-variant">
        Hanya untuk cabang kedai kopi.
      </p>

      <.md_card :if={@coffee?}>
        <form id="table-count" phx-submit="save_count" class="flex flex-wrap items-end gap-3">
          <.md_text_field
            id="table-count-input"
            name="count"
            type="number"
            label="Jumlah meja"
            value={@store.table_count}
            min="0"
            max="200"
            supporting="Pelanggan memindai QR meja untuk memesan menu."
          />
          <.md_button type="submit">Simpan</.md_button>
        </form>
      </.md_card>

      <div :if={@coffee?} class="grid grid-cols-2 gap-4 sm:grid-cols-3 lg:grid-cols-4">
        <.md_card :for={table <- @tables} class="flex flex-col items-center gap-2 text-center">
          <p class="text-title-md text-on-surface">Meja {table.number}</p>
          <div class="w-40">{Phoenix.HTML.raw(TableQr.svg(table.token))}</div>
          <.md_button
            variant="text"
            phx-click={JS.push("regenerate", value: %{id: table.id})}
            data-confirm={"Ganti QR meja #{table.number}? QR yang sudah dicetak tidak berlaku lagi."}
          >
            Ganti QR
          </.md_button>
        </.md_card>
      </div>
    </div>
    """
  end
end
