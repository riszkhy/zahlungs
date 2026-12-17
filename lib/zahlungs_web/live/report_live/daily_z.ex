defmodule ZahlungsWeb.ReportLive.DailyZ do
  @moduledoc """
  The daily Z report of one store (admin only): every shift opened on the
  chosen local date with its expected cash, counted cash and variance, the
  day's totals, and a link to the 58 mm print (`/reports/daily-z/print`).
  The store is the navbar's choice; "all stores" asks for one.
  """
  use ZahlungsWeb, :live_view

  import ZahlungsWeb.MdComponents
  import ZahlungsWeb.DailyZReportHTML, only: [cashier: 1, hm: 2]
  import ZahlungsWeb.ShiftReportHTML, only: [variance_text: 1]

  alias Zahlungs.{LocalTime, Shifts}

  @impl true
  def mount(_params, _session, socket) do
    {:ok, assign(socket, :page_title, "Laporan Z harian")}
  end

  @impl true
  def handle_params(params, _uri, socket) do
    scope = socket.assigns.current_scope
    date = LocalTime.parse_date(params["date"], scope.store)

    report =
      case Shifts.daily_report(scope, date) do
        {:ok, report} -> report
        {:error, :no_store} -> nil
      end

    {:noreply, assign(socket, date: date, report: report)}
  end

  @impl true
  def handle_event("set_date", %{"date" => date}, socket) do
    date = LocalTime.parse_date(date, socket.assigns.current_scope.store)
    {:noreply, push_patch(socket, to: ~p"/reports/daily-z?#{[date: Date.to_iso8601(date)]}")}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      Laporan Z harian
      <:subtitle>Semua shift satu toko pada satu tanggal (khusus admin)</:subtitle>
    </.header>

    <p :if={is_nil(@report)} class="mt-6 text-body-medium text-on-surface-variant">
      Pilih satu toko di atas untuk melihat laporan Z harian.
    </p>

    <div :if={@report} class="mt-4 space-y-4">
      <div class="flex flex-wrap items-end gap-3">
        <form phx-change="set_date" class="w-48">
          <.md_text_field type="date" id="daily-z-date" name="date" label="Tanggal" value={Date.to_iso8601(@date)} />
        </form>
        <.md_button
          :if={@report.shifts != []}
          href={~p"/reports/daily-z/print?#{[date: Date.to_iso8601(@date)]}"}
          target="_blank"
          rel="noopener"
        >
          Cetak laporan Z harian
        </.md_button>
      </div>

      <p :if={@report.shifts == []} class="text-body-medium text-on-surface-variant">
        Belum ada shift pada tanggal ini.
      </p>

      <div :if={@report.shifts != []} class="space-y-4">
        <p :if={!@report.final?} class="text-body-medium text-on-surface-variant">
          Laporan sementara: {length(@report.open_shifts)} shift belum ditutup.
        </p>

        <.md_card class="grid grid-cols-1 gap-2 p-4 sm:grid-cols-3">
          <div>
            <div class="text-body-small text-on-surface-variant">Penjualan bersih</div>
            <div class="text-title-medium">{format_money(@report.totals.net)}</div>
          </div>
          <div>
            <div class="text-body-small text-on-surface-variant">Transaksi</div>
            <div class="text-title-medium">{@report.totals.transactions}</div>
          </div>
          <div>
            <div class="text-body-small text-on-surface-variant">Total selisih (shift tutup)</div>
            <div class="text-title-medium">{variance_text(@report.totals.variance)}</div>
          </div>
        </.md_card>

        <.table id="daily-z-shifts" rows={@report.shifts}>
          <:col :let={%{shift: shift}} label="Shift">
            <.link navigate={~p"/shifts/#{shift.id}"} class="underline">#{shift.id}</.link>
          </:col>
          <:col :let={%{shift: shift}} label="Kasir">{cashier(shift)}</:col>
          <:col :let={%{shift: shift}} label="Buka">{hm(shift.opened_at, @report.store)}</:col>
          <:col :let={%{shift: shift}} label="Tutup">
            {if shift.status == "open", do: "masih buka", else: hm(shift.closed_at, @report.store)}
          </:col>
          <:col :let={%{report: report}} label="Kas seharusnya">{format_money(report.expected_cash)}</:col>
          <:col :let={%{shift: shift}} label="Kas dihitung">
            {if shift.counted_cash, do: format_money(shift.counted_cash), else: "—"}
          </:col>
          <:col :let={%{shift: shift}} label="Selisih">
            {if shift.status == "open", do: "—", else: variance_text(shift.variance)}
          </:col>
        </.table>

        <p class="text-right text-body-medium">
          Total: kas seharusnya {format_money(@report.totals.expected_cash)} · kas dihitung
          {if @report.totals.counted_cash, do: format_money(@report.totals.counted_cash), else: "—"} ·
          <strong>selisih {variance_text(@report.totals.variance)}</strong>
        </p>
      </div>
    </div>
    """
  end
end
