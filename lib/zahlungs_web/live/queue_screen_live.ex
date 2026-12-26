defmodule ZahlungsWeb.QueueScreenLive do
  @moduledoc """
  Layar panggilan (`/q/:token`): the queue numbers of a coffee store, for its
  customers, on a TV in the shop or on their phone (`Zahlungs.QueueScreen`).
  Public: whoever has the link sees it, so it shows no more than `board/2` gives
  and links to nothing. It asks for its store again at every look: a link that
  was replaced goes dark on screens that are open. Nobody stands beside a TV, so
  it recovers by itself: from a dead link that works again, and from a database
  that was away.
  """
  use ZahlungsWeb, :live_view

  alias Phoenix.LiveView.JS
  alias Zahlungs.{Barista, QueueScreen}
  alias ZahlungsWeb.TableQr

  # A number leaves after its ten minutes without anything happening, and a page
  # that shows none looks again.
  @tick_ms 30_000

  @ready_shown 8
  @making_shown 20

  @impl true
  def mount(%{"token" => token}, _session, socket) do
    if connected?(socket), do: :timer.send_interval(@tick_ms, :tick)

    {:ok, socket |> assign(token: token, listening?: false, away?: false) |> clear() |> look()}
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

  # While the database is away the last numbers stay.
  defp look(socket) do
    case QueueScreen.look(socket.assigns.token) do
      {:ok, store, %{ready: ready, making: making}} ->
        socket
        |> listen(store)
        |> assign(store: store, ready: ready, making: making, away?: false)
        |> assign(page_title: "Antrean · #{store.name}")

      :no_link ->
        socket |> clear() |> assign(away?: false)

      :unavailable ->
        assign(socket, away?: true)
    end
  end

  defp clear(socket),
    do: assign(socket, store: nil, ready: [], making: [], page_title: "Antrean")

  defp listen(%{assigns: %{listening?: true}} = socket, _store), do: socket

  defp listen(socket, store) do
    if connected?(socket), do: Barista.subscribe(store.id)
    assign(socket, listening?: connected?(socket))
  end

  @impl true
  def render(%{store: nil, away?: true} = assigns) do
    ~H"""
    <main class="mx-auto max-w-xl p-10">
      <.waiting />
    </main>
    """
  end

  def render(%{store: nil} = assigns) do
    ~H"""
    <main class="mx-auto max-w-xl p-10 text-center">
      <h1 class="text-title-lg">Link layar ini tidak berlaku. Minta link baru ke admin kedai.</h1>
    </main>
    """
  end

  def render(assigns) do
    ~H"""
    <main class="flex min-h-screen flex-col gap-4 p-4 tv:gap-[calc(var(--u)*1.9)] tv:p-[calc(var(--u)*2.5)] tv:[--u:min(1vw,1.778vh)]">
      <div class="flex items-center justify-between gap-4">
        <h1 class="min-w-0 truncate text-[clamp(1.5rem,3vw,3.5rem)] font-semibold leading-tight tv:text-[length:calc(var(--u)*3)]">
          {@store.name}
        </h1>
        <div id="queue-sound" phx-hook="SoundButton" phx-update="ignore" class="hidden shrink-0">
          <.md_button type="button" variant="outlined">Nyalakan suara</.md_button>
        </div>
      </div>

      <p
        id="queue-offline"
        role="status"
        class={["hidden", offline_class()]}
        phx-disconnected={JS.show()}
        phx-connected={JS.hide()}
      >
        {offline_text()}
      </p>
      <.waiting :if={@away?} />

      <div class="grid grow content-start gap-4 tv:grid-cols-[3fr_2fr] tv:content-stretch tv:gap-[calc(var(--u)*2.5)]">
        <section id="queue-ready" class="min-w-0" aria-live="polite">
          <.heading>Siap diambil</.heading>
          <ul class="mt-3 grid grid-cols-3 gap-3 tv:mt-[var(--u)] tv:grid-cols-4 tv:gap-[calc(var(--u)*1.2)]">
            <.ready
              :for={{entry, index} <- @ready |> Enum.take(ready_shown()) |> Enum.with_index()}
              entry={entry}
              newest?={index == 0}
            />
            <%!-- No room for these, but the sound button knows them: they don't
                  beep when one put back brings them into view. --%>
            <li :for={entry <- Enum.drop(@ready, ready_shown())} data-order={entry.key} class="hidden"></li>
          </ul>
          <.more count={length(@ready) - ready_shown()} />
          <p :if={@ready == [] and @making == []} class="mt-6 text-[clamp(1rem,2vw,2rem)] text-on-surface-variant tv:text-[length:calc(var(--u)*2)]">
            Belum ada pesanan.
          </p>
        </section>

        <section id="queue-making" class="flex min-w-0 flex-col">
          <.heading>Sedang dibuat</.heading>
          <ul class="mt-3 grid grid-cols-4 gap-2 tv:mt-[var(--u)] tv:grid-cols-5 tv:gap-[calc(var(--u)*0.9)]">
            <li
              :for={entry <- Enum.take(@making, making_shown())}
              class="flex flex-col justify-center rounded-md3-md bg-surface-container-high px-1 py-2 text-center tv:py-[calc(var(--u)*0.6)]"
            >
              <p class="text-[clamp(1.5rem,2.6vw,3.25rem)] font-semibold leading-tight tabular-nums tv:text-[length:calc(var(--u)*2.6)]">
                <.number entry={entry} />
              </p>
              <.table_name entry={entry} />
            </li>
          </ul>
          <.more count={length(@making) - making_shown()} />

          <div class="mt-auto hidden items-end justify-end gap-3 pt-4 lg:flex tv:flex tv:pt-[var(--u)]">
            <p class="text-body-lg text-on-surface-variant tv:text-[length:calc(var(--u)*1.4)]">Pantau dari HP</p>
            <div class="w-40 shrink-0 bg-white p-2 [&>svg]:h-auto [&>svg]:w-full tv:w-[calc(var(--u)*9)] tv:p-[calc(var(--u)*0.6)]" aria-hidden="true">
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

  defp offline_text, do: "Terputus, menyambung lagi…"

  defp offline_class,
    do: "rounded-md3-md bg-error-container p-3 text-title-lg text-on-error-container"

  # The server is there, its database isn't.
  defp waiting(assigns) do
    ~H"""
    <p id="queue-waiting" role="status" class={offline_class()}>{offline_text()}</p>
    """
  end

  slot :inner_block, required: true

  defp heading(assigns) do
    ~H"""
    <h2 class="text-[clamp(1.25rem,2.4vw,3rem)] font-medium leading-tight tv:text-[length:calc(var(--u)*2.4)]">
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
        "flex flex-col justify-center rounded-md3-lg px-2 py-3 text-center tv:py-[calc(var(--u)*0.9)]",
        if(@newest?,
          do: "col-span-3 bg-primary text-on-primary tv:col-span-4",
          else: "bg-primary-container text-on-primary-container"
        )
      ]}
    >
      <p class={[
        "font-bold leading-none tabular-nums",
        if(@newest?,
          do: "text-[clamp(5rem,15vw,18rem)] tv:text-[length:calc(var(--u)*14.5)]",
          else: "text-[clamp(2.25rem,5vw,6rem)] tv:text-[length:calc(var(--u)*5)]"
        )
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
    <p :if={@entry.table} class="text-[clamp(0.75rem,1.3vw,1.75rem)] leading-tight tv:text-[length:calc(var(--u)*1.3)]">
      Meja {@entry.table}
    </p>
    """
  end

  attr :count, :integer, required: true

  defp more(assigns) do
    ~H"""
    <p :if={@count > 0} class="mt-2 text-[clamp(0.875rem,1.4vw,1.75rem)] text-on-surface-variant tv:mt-[calc(var(--u)*0.6)] tv:text-[length:calc(var(--u)*1.4)]">
      +{@count} lagi
    </p>
    """
  end
end
