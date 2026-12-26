defmodule ZahlungsWeb.QueueScreenLive do
  @moduledoc """
  Layar panggilan (`/q/:token`): the queue numbers of a coffee store, for its
  customers, on a TV in the shop or on their phone (`Zahlungs.QueueScreen`).
  Public: whoever has the link sees it, so it shows no more than `board/2` gives
  and links to nothing. It asks for its store again at every look: a link that
  was replaced goes dark on screens that are open.
  """
  use ZahlungsWeb, :live_view

  alias Phoenix.LiveView.JS
  alias Zahlungs.{Barista, QueueScreen}
  alias ZahlungsWeb.TableQr

  # A number leaves after its ten minutes without anything happening.
  @tick_ms 30_000

  @ready_shown 8
  @making_shown 20

  @impl true
  def mount(%{"token" => token}, _session, socket) do
    socket = socket |> assign(token: token, page_title: "Antrean") |> look()

    if store = connected?(socket) && socket.assigns.store do
      Barista.subscribe(store.id)
      :timer.send_interval(@tick_ms, :tick)
    end

    {:ok, socket}
  end

  @impl true
  def handle_info({:barista_changed, _store_id}, socket), do: {:noreply, look_again(socket)}
  def handle_info(:tick, socket), do: {:noreply, look_again(socket)}

  # Beeps for a number that wasn't ready at the last look; not on a page that
  # just came back, which is as good as opened now.
  defp look_again(%{assigns: before} = socket) do
    socket = look(socket)
    called = Enum.map(before.ready, & &1.key)
    new? = Enum.any?(socket.assigns.ready, &(&1.key not in called))

    if before.store && new?, do: push_event(socket, "beep", %{type: "ok"}), else: socket
  end

  defp look(socket) do
    case QueueScreen.get_store(socket.assigns.token) do
      nil ->
        assign(socket, store: nil, ready: [], making: [], page_title: "Antrean")

      store ->
        %{ready: ready, making: making} = QueueScreen.board(store)
        title = "Antrean · #{store.name}"
        assign(socket, store: store, ready: ready, making: making, page_title: title)
    end
  end

  @impl true
  def render(%{store: nil} = assigns) do
    ~H"""
    <main class="mx-auto max-w-xl p-10 text-center">
      <h1 class="text-title-lg">Link layar ini tidak berlaku. Minta link baru ke admin kedai.</h1>
    </main>
    """
  end

  def render(assigns) do
    ~H"""
    <main class="flex min-h-screen flex-col gap-4 p-4 lg:gap-6 lg:p-8">
      <div class="flex items-center justify-between gap-4">
        <h1 class="min-w-0 truncate text-[clamp(1.5rem,3vw,3.5rem)] font-semibold leading-tight">
          {@store.name}
        </h1>
        <div id="queue-sound" phx-hook="SoundButton" phx-update="ignore" class="hidden shrink-0">
          <.md_button type="button" variant="outlined">Nyalakan suara</.md_button>
        </div>
      </div>

      <p
        id="queue-offline"
        role="status"
        class="hidden rounded-md3-md bg-error-container p-3 text-title-lg text-on-error-container"
        phx-disconnected={JS.show()}
        phx-connected={JS.hide()}
      >
        Terputus, menyambung lagi…
      </p>

      <div class="grid grow content-start gap-4 lg:grid-cols-[3fr_2fr] lg:content-stretch lg:gap-8">
        <section id="queue-ready" class="min-w-0" aria-live="polite">
          <.heading>Siap diambil</.heading>
          <ul class="mt-3 grid grid-cols-3 gap-3 lg:mt-4 lg:grid-cols-4 lg:gap-4">
            <.ready
              :for={{entry, index} <- @ready |> Enum.take(ready_shown()) |> Enum.with_index()}
              entry={entry}
              newest?={index == 0}
            />
          </ul>
          <.more count={length(@ready) - ready_shown()} />
          <p :if={@ready == [] and @making == []} class="mt-6 text-[clamp(1rem,2vw,2rem)] text-on-surface-variant">
            Belum ada pesanan.
          </p>
        </section>

        <section id="queue-making" class="flex min-w-0 flex-col">
          <.heading>Sedang dibuat</.heading>
          <ul class="mt-3 grid grid-cols-4 gap-2 lg:mt-4 lg:grid-cols-5 lg:gap-3">
            <li
              :for={entry <- Enum.take(@making, making_shown())}
              class="flex flex-col justify-center rounded-md3-md bg-surface-container-high px-1 py-2 text-center"
            >
              <p class="text-[clamp(1.5rem,2.6vw,3.25rem)] font-semibold leading-tight tabular-nums">
                <.number entry={entry} />
              </p>
              <.table_name entry={entry} />
            </li>
          </ul>
          <.more count={length(@making) - making_shown()} />

          <div class="mt-auto hidden items-end justify-end gap-3 pt-4 lg:flex">
            <p class="text-[clamp(0.875rem,1.2vw,1.5rem)] text-on-surface-variant">Pantau dari HP</p>
            <div class="w-[clamp(6rem,8vw,10rem)] shrink-0 bg-white p-2 [&>svg]:h-auto [&>svg]:w-full" aria-hidden="true">
              {Phoenix.HTML.raw(TableQr.qr(TableQr.link("/q/" <> @store.screen_token)))}
            </div>
          </div>
        </section>
      </div>
    </main>
    """
  end

  defp ready_shown, do: @ready_shown
  defp making_shown, do: @making_shown

  slot :inner_block, required: true

  defp heading(assigns) do
    ~H"""
    <h2 class="text-[clamp(1.25rem,2.4vw,3rem)] font-medium leading-tight">
      {render_slot(@inner_block)}
    </h2>
    """
  end

  attr :entry, :map, required: true
  attr :newest?, :boolean, required: true

  # `data-order` and `data-beeps` are for SoundButton: see app.js.
  defp ready(assigns) do
    ~H"""
    <li
      data-order={@entry.key}
      data-beeps
      class={[
        "flex flex-col justify-center rounded-md3-lg px-2 py-3 text-center",
        if(@newest?,
          do: "col-span-3 bg-primary text-on-primary lg:col-span-4",
          else: "bg-primary-container text-on-primary-container"
        )
      ]}
    >
      <p class={[
        "font-bold leading-none tabular-nums",
        if(@newest?, do: "text-[clamp(5rem,15vw,18rem)]", else: "text-[clamp(2.25rem,5vw,6rem)]")
      ]}>
        <.number entry={@entry} />
      </p>
      <.table_name entry={@entry} />
    </li>
    """
  end

  attr :entry, :map, required: true

  defp number(assigns), do: ~H|<span class="sr-only">Antrean </span>{@entry.number}|

  attr :entry, :map, required: true

  defp table_name(assigns) do
    ~H"""
    <p :if={@entry.table} class="text-[clamp(0.75rem,1.3vw,1.75rem)] leading-tight">
      Meja {@entry.table}
    </p>
    """
  end

  attr :count, :integer, required: true

  defp more(assigns) do
    ~H"""
    <p :if={@count > 0} class="mt-2 text-[clamp(0.875rem,1.4vw,1.75rem)] text-on-surface-variant">
      +{@count} lagi
    </p>
    """
  end
end
