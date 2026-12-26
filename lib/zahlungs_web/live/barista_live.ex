defmodule ZahlungsWeb.BaristaLive do
  @moduledoc """
  Layar barista: the paid orders of a coffee store, a card each, finished with
  one tap (`Zahlungs.Barista`). For any signed-in user of the store; the store
  is the scope's. Every tablet of the store shows the same.
  """
  use ZahlungsWeb, :live_view

  alias Phoenix.LiveView.JS
  alias Zahlungs.{Barista, Stores}

  # The minutes go on, and an old order leaves, without anything happening.
  @tick_ms 30_000

  # A finished card makes room for the next one: a second tap this soon was
  # meant for the first.
  @double_tap_ms 400

  @impl true
  def mount(_params, _session, socket) do
    store = socket.assigns.current_scope.store
    state = state(store)

    if state == :open and connected?(socket) do
      Barista.subscribe(store.id)
      :timer.send_interval(@tick_ms, :tick)
    end

    {:ok,
     socket
     |> assign(state: state, waiting: [], done: [], moved_at: nil, page_title: "Layar barista")
     |> load()}
  end

  defp state(nil), do: :no_store
  defp state(store), do: if(Stores.business_type(store) == "coffee", do: :open, else: :retail)

  @impl true
  def handle_event("finish", %{"id" => id}, socket),
    do: {:noreply, press(socket, &Barista.finish(&1, id))}

  def handle_event("undo", %{"id" => id}, socket),
    do: {:noreply, press(socket, &Barista.undo(&1, id))}

  @impl true
  def handle_info({:barista_changed, _store_id}, socket), do: {:noreply, reload(socket)}
  def handle_info(:tick, socket), do: {:noreply, reload(socket)}

  defp press(%{assigns: %{state: :open}} = socket, fun) do
    moved_at = socket.assigns.moved_at

    if moved_at && System.monotonic_time(:millisecond) - moved_at < @double_tap_ms do
      socket
    else
      fun.(socket.assigns.current_scope)
      socket = reload(socket)
      # From when the cards move, not from the tap: the database may be slow.
      assign(socket, :moved_at, System.monotonic_time(:millisecond))
    end
  end

  defp press(socket, _fun), do: socket

  # Beeps for an order this screen hasn't shown, whichever look finds it first.
  defp reload(socket) do
    known = MapSet.new(socket.assigns.waiting ++ socket.assigns.done, & &1.id)
    socket = load(socket)
    new? = Enum.any?(to_make(socket.assigns.waiting), &(&1.id not in known))
    if new?, do: push_event(socket, "beep", %{type: "ok"}), else: socket
  end

  defp load(%{assigns: %{state: :open}} = socket) do
    now = NaiveDateTime.utc_now()
    %{waiting: waiting, done: done} = Barista.list(socket.assigns.current_scope, now)

    title =
      case length(to_make(waiting)) do
        0 -> "Layar barista"
        count -> "(#{count}) Layar barista"
      end

    assign(socket, waiting: waiting, done: done, now: now, page_title: title)
  end

  defp load(socket), do: socket

  defp to_make(orders), do: Enum.reject(orders, &Barista.cancelled?/1)

  @impl true
  def render(assigns) do
    ~H"""
    <div class="md3 -m-6 rounded-xl bg-surface p-4 text-on-surface">
      <div class="flex min-h-12 flex-wrap items-center justify-between gap-3">
        <h1 class="text-headline-sm">Layar barista</h1>
        <div
          :if={@state == :open}
          id="barista-sound"
          phx-hook="SoundButton"
          phx-update="ignore"
          class="hidden"
        >
          <.md_button type="button" variant="outlined">Nyalakan suara</.md_button>
        </div>
      </div>

      <p :if={@state == :no_store} class="mt-6 text-body-lg">
        Pilih satu toko dulu di bagian atas untuk melihat pesanannya.
      </p>
      <p :if={@state == :retail} class="mt-6 text-body-lg">
        Halaman ini khusus cabang kedai kopi.
      </p>

      <div :if={@state == :open}>
        <p
          id="barista-offline"
          role="status"
          class="mt-3 hidden rounded-md3-md bg-error-container p-3 text-title-md text-on-error-container"
          phx-disconnected={JS.show()}
          phx-connected={JS.hide()}
        >
          Terputus, menyambung lagi…
        </p>

        <p :if={@waiting == []} class="py-16 text-center text-title-lg text-on-surface-variant">
          Belum ada pesanan.
        </p>

        <ul class="mt-4 grid gap-3 sm:grid-cols-2 lg:grid-cols-3 xl:grid-cols-4">
          <.card :for={order <- @waiting} order={order} now={@now} />
        </ul>

        <section id="barista-done" class={["mt-8", @done == [] && "hidden"]}>
          <h2 class="text-title-lg">Baru selesai</h2>
          <ul class="mt-2 divide-y divide-outline-variant">
            <li :for={order <- @done} class="flex items-center justify-between gap-3 py-2">
              <div class="min-w-0">
                <p class="text-title-md">
                  <.number order={order} /><span :if={order.sale.table_number} class="font-normal">
                    · {table_name(order.sale)}</span>
                </p>
                <p class="text-body-md text-on-surface-variant">{summary(order.sale.items)}</p>
              </div>
              <.md_button
                type="button"
                variant="outlined"
                class="min-h-12 shrink-0"
                phx-click="undo"
                phx-value-id={order.id}
                aria-label={"Kembalikan antrean #{order.number}"}
              >
                Kembalikan
              </.md_button>
            </li>
          </ul>
        </section>
      </div>
    </div>
    """
  end

  attr :order, :map, required: true
  attr :now, :any, required: true

  defp card(assigns) do
    assigns = assign(assigns, :cancelled?, Barista.cancelled?(assigns.order))

    ~H"""
    <li
      id={"barista-#{@order.id}"}
      class={[
        "flex flex-col rounded-md3-md p-4",
        if(@cancelled?,
          do: "bg-error-container text-on-error-container",
          else: "bg-surface-container-high text-on-surface"
        )
      ]}
    >
      <div class="flex items-baseline justify-between gap-3">
        <p class="text-headline-lg font-semibold tabular-nums"><.number order={@order} /></p>
        <p class="text-title-md">{waited(@order, @now)}</p>
      </div>
      <p :if={@order.sale.table_number} class="break-words text-title-md">{table_name(@order.sale)}</p>
      <p :if={@cancelled?} class="mt-1 text-title-lg">Dibatalkan</p>

      <ul class="mt-3 grow space-y-3">
        <li :for={item <- @order.sale.items} class="flex gap-2 text-title-lg">
          <span class="shrink-0 tabular-nums">{item.quantity}×</span>
          <div class="min-w-0 break-words">
            {item.product.name}
            <p :for={line <- item_choice(item)} class="text-body-lg">{line}</p>
          </div>
        </li>
      </ul>

      <.md_button
        type="button"
        variant={if @cancelled?, do: "outlined", else: "filled"}
        class="mt-4 min-h-12 w-full"
        phx-click="finish"
        phx-value-id={@order.id}
        aria-label={"#{if @cancelled?, do: "Tutup", else: "Selesai"} antrean #{@order.number}"}
      >
        {if @cancelled?, do: "Tutup", else: "Selesai"}
      </.md_button>
    </li>
    """
  end

  attr :order, :map, required: true

  defp number(assigns), do: ~H|<span class="sr-only">Antrean </span>{@order.number}|

  defp table_name(sale), do: "Meja #{sale.table_number} · #{sale.order_name}"

  defp summary(items), do: Enum.map_join(items, ", ", &"#{&1.quantity}× #{&1.product.name}")

  defp waited(order, now) do
    case div(max(NaiveDateTime.diff(now, order.inserted_at), 0), 60) do
      0 -> "baru saja"
      minutes when minutes < 60 -> "#{minutes} menit"
      minutes -> "#{div(minutes, 60)} jam #{rem(minutes, 60)} menit"
    end
  end
end
