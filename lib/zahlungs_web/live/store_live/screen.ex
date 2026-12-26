defmodule ZahlungsWeb.StoreLive.Screen do
  @moduledoc """
  The link of a coffee store's queue screen (`/admin/stores/:id/screen`, admin
  only): make it, open it on a TV, and replace it when it got around too far.
  Replacing asks first: every screen with the old link goes dark.
  """
  use ZahlungsWeb, :live_view

  alias Zahlungs.{QueueScreen, Stores}
  alias ZahlungsWeb.TableQr

  @not_coffee "Layar panggilan hanya untuk cabang Kedai kopi. Ubah jenis usaha cabang di halaman Toko."

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    store = Stores.get_store!(id)

    {:ok,
     socket
     |> assign(page_title: "Layar panggilan #{store.name}", replacing?: false)
     |> assign_store(store)}
  end

  # Another tab may have made one since: that one stays.
  @impl true
  def handle_event("create", _params, socket) do
    case Stores.get_store!(socket.assigns.store.id) do
      %{screen_token: nil} -> {:noreply, new_link(socket, "Link layar dibuat.")}
      store -> {:noreply, assign_store(socket, store)}
    end
  end

  def handle_event("ask_replace", _params, socket),
    do: {:noreply, assign(socket, :replacing?, socket.assigns.address != nil)}

  def handle_event("cancel_replace", _params, socket),
    do: {:noreply, assign(socket, :replacing?, false)}

  def handle_event("confirm_replace", _params, %{assigns: %{replacing?: true}} = socket) do
    message = "Link diganti. Buka link yang baru di layar kedai."
    {:noreply, socket |> assign(:replacing?, false) |> new_link(message)}
  end

  def handle_event("confirm_replace", _params, socket), do: {:noreply, socket}

  defp new_link(socket, message) do
    case QueueScreen.new_link(socket.assigns.current_user, socket.assigns.store.id) do
      {:ok, store} -> socket |> assign_store(store) |> put_flash(:info, message)
      {:error, reason} -> put_flash(socket, :error, refusal(reason))
    end
  end

  defp assign_store(socket, store) do
    assign(socket,
      store: store,
      coffee?: Stores.business_type(store) == "coffee",
      address: store.screen_token && TableQr.link("/q/" <> store.screen_token)
    )
  end

  defp refusal(:not_admin), do: "Hanya admin yang bisa mengatur layar panggilan."
  defp refusal(:not_coffee), do: @not_coffee
  defp refusal(:not_found), do: "Cabang ini tidak ditemukan."

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :not_coffee, @not_coffee)

    ~H"""
    <div class="md3 -m-6 rounded-xl bg-surface p-4 text-on-surface sm:p-6">
      <div class="mx-auto max-w-3xl space-y-4">
        <.md_button variant="text" navigate={~p"/admin/stores"} class="-ml-3">
          <:icon><.md_icon name="arrow_back" /></:icon>
          Kembali ke Toko
        </.md_button>

        <h1 class="text-title-lg">Layar panggilan · {@store.name}</h1>

        <p :if={not @coffee?} class="text-body-md text-on-surface-variant">{@not_coffee}</p>

        <.md_card :if={@coffee? and is_nil(@address)} variant="outlined">
          <p class="mb-3 text-body-md text-on-surface-variant">
            Layar untuk pelanggan: nomor antrean yang sedang dibuat dan yang siap diambil.
            Isinya mengikuti tombol Selesai di Layar barista. Buka linknya di TV kedai atau
            di HP pelanggan, tanpa login.
          </p>
          <.md_button type="button" phx-click="create" phx-disable-with="Membuat...">
            Buat link
          </.md_button>
        </.md_card>

        <.md_card :if={@coffee? and @address} variant="outlined">
          <div class="flex flex-col gap-6 sm:flex-row sm:items-start">
            <div
              role="img"
              aria-label="QR layar panggilan"
              class="mx-auto w-40 shrink-0 rounded-md3-sm bg-white [&>svg]:h-auto [&>svg]:w-full"
            >
              {Phoenix.HTML.raw(TableQr.qr(@address))}
            </div>
            <div class="min-w-0 grow space-y-4">
              <p class="flex items-center gap-1 text-title-md">
                <span class="min-w-0 break-all">{@address}</span>
                <.md_copy_button value={@address} what="link" />
              </p>
              <p class="text-body-md text-on-surface-variant">
                Buka link ini di TV kedai. Pelanggan bisa memantau dari HP dengan memindai QR yang
                tampil di layar. Isinya mengikuti tombol Selesai di Layar barista. Ketuk layarnya
                sekali supaya bunyinya menyala.
              </p>
              <div class="flex flex-wrap gap-2">
                <.md_button variant="tonal" href={@address} target="_blank" rel="noopener">
                  <:icon><.md_icon name="open_in_new" /></:icon>
                  Buka layar <span class="sr-only">(tab baru)</span>
                </.md_button>
                <.md_button variant="text" type="button" phx-click="ask_replace" class="!text-error">
                  Ganti link
                </.md_button>
              </div>
            </div>
          </div>
        </.md_card>
      </div>

      <.md_dialog :if={@replacing?} id="replace-dialog" show on_cancel={JS.push("cancel_replace")}>
        <:title>Ganti link layar?</:title>
        <p class="mt-2 text-body-md">
          Layar dan HP yang memakai link lama langsung berhenti. Buka link yang baru di layar kedai.
        </p>
        <:actions>
          <.md_button variant="text" type="button" phx-click="cancel_replace">Batal</.md_button>
          <.md_button variant="danger" type="button" phx-click="confirm_replace">
            Ganti link
          </.md_button>
        </:actions>
      </.md_dialog>
    </div>
    """
  end
end
