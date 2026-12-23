defmodule ZahlungsWeb.PlatformLive.CentralTransactions do
  @moduledoc """
  The platform operator's "Transaksi" of central services
  (`Zahlungs.Services.CentralDesk`), of every organization. "Perlu ditangani"
  lists those an answer of SBI contradicts and those waiting too long;
  "Semua" (`?bagian=semua`) every one, filtered and paged. Every change goes
  through the popup of `ZahlungsWeb.CentralAction`.

  It shows the operator's cost and SBI's own words: for the operator only.
  Lists follow changes as they happen, and each minute, when another service
  may have waited too long.
  """
  use ZahlungsWeb, :live_view

  alias Zahlungs.LocalTime
  alias Zahlungs.Services.CentralDesk
  alias ZahlungsWeb.{CentralAction, ServiceCorrection}
  alias ZahlungsWeb.ServiceLive.Index, as: Layanan

  @per_page 25
  @tick :timer.minutes(1)

  @statuses [{"Semua status", ""}, {"Diproses", "processing"}] ++
              [{"Berhasil", "success"}, {"Gagal", "failed"}]

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket) do
      CentralDesk.subscribe()
      Process.send_after(self(), :tick, @tick)
    end

    today = LocalTime.today()

    {:ok,
     socket
     |> assign(page_title: "Transaksi layanan pusat", page: 1, per_page: @per_page)
     |> assign(from: Date.to_iso8601(Date.beginning_of_month(today)), to: Date.to_iso8601(today))
     |> assign(organization: "", status: "", q: "")
     |> CentralAction.init()}
  end

  @impl true
  def handle_params(params, _url, socket) do
    section = if params["bagian"] == "semua", do: :all, else: :attention
    {:noreply, socket |> assign(:section, section) |> load()}
  end

  @impl true
  def handle_event("filter", params, socket) do
    fields = for key <- ~w(from to organization status q)a, do: {key, params["#{key}"] || ""}
    {:noreply, socket |> assign(fields) |> assign(:page, 1) |> load()}
  end

  def handle_event("page", %{"to" => to}, socket) do
    case Integer.parse(to_string(to)) do
      {page, ""} when page > 0 -> {:noreply, socket |> assign(:page, page) |> load()}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("act", params, socket),
    do: {:noreply, CentralAction.open(socket, params["id"], params["action"])}

  def handle_event("cancel_act", _params, socket), do: {:noreply, CentralAction.close(socket)}

  def handle_event("confirm_act", params, socket) do
    case CentralAction.confirm(socket, params) do
      {:done, _service, socket} -> {:noreply, load(socket)}
      # Typing a reason keeps the popup; a changed service closed it.
      {:stay, %{assigns: %{acting: nil}} = socket} -> {:noreply, load(socket)}
      {:stay, socket} -> {:noreply, socket}
    end
  end

  def handle_event("recheck", params, socket) do
    socket =
      case CentralDesk.recheck(socket.assigns.current_user, params["id"]) do
        {:ok, %{status: "processing"}} ->
          put_flash(socket, :info, "SBI belum memberi status akhir.")

        {:ok, service} ->
          put_flash(socket, :info, "SBI sudah menjawab: #{service.code} #{answered(service)}.")

        {:error, _reason} ->
          put_flash(socket, :error, "Transaksi ini tidak bisa ditanyakan ke SBI.")
      end

    {:noreply, load(socket)}
  end

  defp answered(%{status: "success"}), do: "berhasil"
  defp answered(_failed), do: "gagal"

  @impl true
  def handle_info(:tick, socket) do
    Process.send_after(self(), :tick, @tick)
    {:noreply, load(socket)}
  end

  def handle_info({:service_changed, _id}, socket), do: {:noreply, load(socket)}

  defp load(%{assigns: %{section: :attention}} = socket) do
    {:ok, services} = CentralDesk.attention(socket.assigns.current_user)
    assign(socket, services: services, waiting: length(services), total: 0, valid_dates: true)
  end

  # A page past the end falls back to the last one that exists.
  defp load(%{assigns: %{section: :all}} = socket) do
    operator = socket.assigns.current_user
    {:ok, waiting} = CentralDesk.count_attention(operator)
    {:ok, organizations} = CentralDesk.organizations(operator)
    socket = assign(socket, waiting: waiting, organizations: organizations)

    case filters(socket.assigns) do
      {:ok, filters} ->
        {:ok, total} = CentralDesk.count(operator, filters)
        page = min(socket.assigns.page, max(1, ceil(total / @per_page)))
        paged = filters ++ [limit: @per_page, offset: (page - 1) * @per_page]
        {:ok, services} = CentralDesk.list(operator, paged)
        assign(socket, services: services, total: total, page: page, valid_dates: true)

      :error ->
        assign(socket, services: [], total: 0, page: 1, valid_dates: false)
    end
  end

  defp filters(assigns) do
    with {:ok, from} <- Date.from_iso8601(assigns.from),
         {:ok, to} <- Date.from_iso8601(assigns.to) do
      {:ok,
       [
         date_from: from,
         date_to: to,
         organization_id: organization_id(assigns),
         status: assigns.status,
         search: assigns.q
       ]}
    else
      _ -> :error
    end
  end

  # Only one of those offered; anything else is all of them.
  defp organization_id(%{organization: text, organizations: organizations}) do
    Enum.find_value(organizations, fn {_name, id} -> if to_string(id) == text, do: id end)
  end

  @impl true
  def render(assigns) do
    assigns = assign(assigns, :statuses, @statuses)

    ~H"""
    <div class="md3 -m-6 rounded-xl bg-surface p-4 text-on-surface sm:p-6">
      <.md_button variant="text" navigate={~p"/platform/services"} class="-ml-3">
        <:icon><.md_icon name="arrow_back" class="size-5" /></:icon>
        Layanan pusat
      </.md_button>
      <h1 class="mt-2 text-title-lg">Transaksi</h1>
      <p class="mt-1 max-w-xl text-body-md text-on-surface-variant">
        Layanan pusat yang dijual semua usaha.
      </p>

      <div class="mt-4 flex flex-wrap items-center gap-2">
        <.md_chip
          selected={@section == :attention}
          phx-click={JS.patch(~p"/platform/services/transactions")}
        >
          Perlu ditangani{if @waiting > 0, do: " (#{@waiting})"}
        </.md_chip>
        <.md_chip
          selected={@section == :all}
          phx-click={JS.patch(~p"/platform/services/transactions?bagian=semua")}
        >
          Semua
        </.md_chip>
        <.md_button variant="text" navigate={~p"/platform/services/reconcile"}>
          Rekonsiliasi SBI
        </.md_button>
      </div>

      <form
        :if={@section == :all}
        id="central-transactions-filter"
        phx-change="filter"
        phx-submit="filter"
        class="mt-4 grid grid-cols-2 items-end gap-3 lg:grid-cols-6"
      >
        <.md_text_field type="date" name="from" value={@from} label="Dari" />
        <.md_text_field type="date" name="to" value={@to} label="Sampai" />
        <.md_text_field
          type="select"
          name="organization"
          value={@organization}
          label="Usaha"
          prompt="Semua usaha"
          options={@organizations}
        />
        <.md_text_field
          type="select"
          name="status"
          value={@status}
          label="Status"
          options={@statuses}
        />
        <div class="col-span-2">
          <.md_search
            id="central-transactions-search"
            name="q"
            value={@q}
            placeholder="Nomor tujuan atau kode"
            phx-debounce="300"
            autocomplete="off"
            aria-label="Cari"
          />
        </div>
      </form>

      <p :if={@services == []} class="mt-6 text-body-md text-on-surface-variant">
        {empty_text(@section, @valid_dates)}
      </p>

      <ul id="central-transactions" class="mt-4 space-y-3">
        <.service :for={service <- @services} service={service} />
      </ul>

      <.pagination
        :if={@section == :all}
        page={@page}
        per_page={@per_page}
        total={@total}
        noun="transaksi"
      />

      <CentralAction.popup :if={@acting} acting={@acting} />
    </div>
    """
  end

  defp empty_text(:attention, _valid?), do: "Tidak ada yang perlu ditangani."
  defp empty_text(:all, false), do: "Pilih rentang tanggal yang valid."
  defp empty_text(:all, true), do: "Belum ada transaksi pada pilihan ini."

  attr :service, :map, required: true

  defp service(assigns) do
    assigns = assign(assigns, :problem, problem(assigns.service))

    ~H"""
    <li id={"service-#{@service.id}"} class="rounded-md3-md bg-surface-container-low p-4 text-body-md">
      <div class="flex flex-wrap items-start justify-between gap-x-4 gap-y-1">
        <div class="min-w-0 flex-1 basis-56">
          <.md_badge :if={@problem} tone={elem(@problem, 0)}>{elem(@problem, 1)}</.md_badge>
          <p class="break-words text-title-sm">{@service.product_name}</p>
          <p class="break-words">
            {@service.store.organization.name} · {@service.store.name}
          </p>
          <p class="flex items-center font-medium">
            {Layanan.group_digits(@service.customer_ref)}
            <.md_copy_button value={@service.customer_ref} class="ml-1" />
          </p>
          <p class="break-words text-body-sm text-on-surface-variant">
            {time(@service)} · {@service.code}
          </p>
        </div>
        <div class="text-right tabular-nums">
          <ServiceCorrection.status_badge status={@service.status} />
          <p class="mt-1 whitespace-nowrap">Harga usaha {format_price(@service.cost)}</p>
          <p class="whitespace-nowrap text-body-sm text-on-surface-variant">
            Modal SBI {if @service.provider_cost, do: format_price(@service.provider_cost), else: "-"}
          </p>
        </div>
      </div>

      <p :if={@service.review_reason} class="mt-2 break-words font-medium text-warning">
        {@service.review_reason}
      </p>
      <p :if={waiting?(@service)} class="mt-2 text-warning">
        Diproses {waited(@service)}. {if @service.sent_at,
          do: "Periksa di aplikasi SBI sebelum menandainya.",
          else: "Belum terkirim ke SBI."}
      </p>
      <p :if={@service.provider_note} class="mt-1 break-words text-body-sm text-on-surface-variant">
        SBI: {@service.provider_note}
      </p>
      <p :if={@service.correction_reason} class="mt-1 break-words text-body-sm text-on-surface-variant">
        Dikoreksi: {@service.correction_reason}
      </p>

      <div class="mt-3 flex flex-wrap gap-2 empty:hidden">
        <.md_button
          :if={@service.status == "processing" and @service.sent_at != nil}
          variant="tonal"
          type="button"
          phx-click={JS.push("recheck", value: %{id: @service.id})}
          phx-disable-with="Menanyakan SBI..."
        >
          Cek status SBI
        </.md_button>
        <CentralAction.buttons service={@service} />
      </div>
    </li>
    """
  end

  defp problem(%{review_reason: reason}) when is_binary(reason), do: {"error", "Bertentangan"}

  defp problem(service),
    do: if(waiting?(service), do: {"warning", "Terlalu lama"})

  defp waiting?(service), do: Zahlungs.Services.awaiting_too_long?(service)

  defp waited(service) do
    minutes = NaiveDateTime.utc_now() |> NaiveDateTime.diff(service.inserted_at) |> div(60)

    cond do
      minutes < 60 -> "#{minutes} menit"
      minutes < 1440 -> "#{div(minutes, 60)} jam #{rem(minutes, 60)} menit"
      true -> "#{div(minutes, 1440)} hari"
    end
  end

  defp time(service) do
    service.inserted_at
    |> LocalTime.to_local(service.store)
    |> Calendar.strftime("%d %b %Y %H:%M")
  end
end
