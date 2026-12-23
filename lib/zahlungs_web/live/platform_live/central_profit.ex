defmodule ZahlungsWeb.PlatformLive.CentralProfit do
  @moduledoc """
  The platform operator's "Laporan untung": what central services earned over a
  range of days (`Zahlungs.Services.CentralProfit`), per organization and per
  category. The range is in the address (`from`, `to`), this month by default.
  What the sums leave out is told below them.
  """
  use ZahlungsWeb, :live_view

  alias Zahlungs.{LocalTime, Services}
  alias Zahlungs.Services.CentralProfit

  # How many days of decided failures are linked; the rest are counted.
  @dates_shown 10

  @impl true
  def mount(_params, _session, socket),
    do: {:ok, assign(socket, page_title: "Laporan untung")}

  @impl true
  def handle_params(params, _url, socket) do
    today = LocalTime.today()
    from = typed(params, "from", Date.beginning_of_month(today))
    to = typed(params, "to", today)

    {:noreply,
     assign(socket, from: from, to: to, report: report(socket.assigns.current_user, from, to))}
  end

  @impl true
  def handle_event("filter", params, socket) do
    range = [from: typed(params, "from", ""), to: typed(params, "to", "")]
    {:noreply, push_patch(socket, to: ~p"/platform/services/profit?#{range}", replace: true)}
  end

  defp typed(params, key, default) do
    case Map.fetch(params, key) do
      {:ok, text} when is_binary(text) -> text
      {:ok, _not_text} -> ""
      :error -> to_string(default)
    end
  end

  # nil when the dates are no range.
  defp report(operator, from, to) do
    with {:ok, from} <- date(from),
         {:ok, to} <- date(to),
         {:ok, report} <- CentralProfit.report(operator, from, to) do
      report
    else
      _ -> nil
    end
  end

  # Years the database can't hold are no dates here.
  defp date(text) do
    case Date.from_iso8601(text) do
      {:ok, %Date{year: year} = date} when year in 2000..2999 -> {:ok, date}
      _ -> :error
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="md3 -m-6 rounded-xl bg-surface p-4 text-on-surface sm:p-6">
      <.md_button variant="text" navigate={~p"/platform/services"} class="-ml-3">
        <:icon><.md_icon name="arrow_back" class="size-5" /></:icon>
        Layanan pusat
      </.md_button>
      <h1 class="mt-2 text-title-lg">Laporan untung</h1>
      <p class="mt-1 max-w-xl text-body-md text-on-surface-variant">
        Harga usaha dikurangi modal SBI, dari layanan pusat yang berhasil. Hanya Anda yang melihatnya.
      </p>

      <form
        id="central-profit-filter"
        phx-change="filter"
        phx-submit="filter"
        class="mt-4 grid max-w-md grid-cols-2 gap-3"
      >
        <.md_text_field type="date" name="from" value={@from} label="Dari" />
        <.md_text_field type="date" name="to" value={@to} label="Sampai" />
      </form>

      <p :if={is_nil(@report)} role="alert" class="mt-6 text-body-md text-error">
        Pilih rentang tanggal yang valid.
      </p>
      <.figures :if={@report} report={@report} />
    </div>
    """
  end

  attr :report, :map, required: true

  defp figures(assigns) do
    assigns = assign(assigns, :dates_shown, @dates_shown)

    ~H"""
    <p :if={@report.count == 0} class="mt-6 text-body-md text-on-surface-variant">
      Belum ada layanan berhasil pada rentang ini.
    </p>

    <div :if={@report.count > 0}>
      <dl id="profit-total" class="mt-6 grid gap-3 sm:grid-cols-3">
        <.total label="Harga usaha" amount={@report.price} />
        <.total label="Modal SBI" amount={@report.cost} />
        <.total label="Untung" amount={@report.profit} />
      </dl>
      <p class="mt-2 text-body-md text-on-surface-variant">{@report.count} transaksi</p>

      <.rows id="profit-organizations" title="Per usaha" rows={named(@report.by_organization)} />
      <.rows id="profit-categories" title="Per kategori" rows={labelled(@report.by_category)} />
    </div>

    <ul
      :if={@report.unknown_cost + @report.decided_failures.count + @report.in_review > 0}
      id="profit-notes"
      class="mt-6 max-w-xl space-y-2 text-body-md text-on-surface-variant"
    >
      <li :if={@report.unknown_cost > 0}>
        {@report.unknown_cost} transaksi berhasil belum tercatat modalnya, jadi tidak dihitung.
      </li>
      <li :if={@report.decided_failures.count > 0}>
        {@report.decided_failures.count} layanan digagalkan lewat keputusan. Bila SBI tetap memotong, rugi
        sampai {format_price(@report.decided_failures.cost)}{if @report.decided_failures.unknown_cost > 0,
          do: ", ditambah #{@report.decided_failures.unknown_cost} yang modalnya belum tercatat"}.
        Cek di Rekonsiliasi SBI:
        <.link
          :for={date <- Enum.take(@report.decided_failures.dates, @dates_shown)}
          navigate={~p"/platform/services/reconcile?#{[tanggal: Date.to_iso8601(date)]}"}
          class="mr-2 whitespace-nowrap text-primary underline"
        >
          {Calendar.strftime(date, "%d %b %Y")}
        </.link>
        <span :if={length(@report.decided_failures.dates) > @dates_shown}>
          dan {length(@report.decided_failures.dates) - @dates_shown} tanggal lain
        </span>
      </li>
      <li :if={@report.in_review > 0}>
        {@report.in_review} layanan bertentangan dengan jawaban SBI, jadi angka bisa berubah.
        <.link navigate={~p"/platform/services/transactions"} class="text-primary underline">
          Putuskan di Transaksi
        </.link>
      </li>
    </ul>
    """
  end

  attr :label, :string, required: true
  attr :amount, Decimal, required: true

  defp total(assigns) do
    ~H"""
    <div class="rounded-md3-md bg-surface-container-low px-4 py-3">
      <dt class="text-body-md text-on-surface-variant">{@label}</dt>
      <dd class={["mt-1 text-title-lg tabular-nums", loss(@amount)]}>{format_price(@amount)}</dd>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true
  attr :rows, :list, required: true, doc: "`{name, row}` pairs"

  # A table where there is room, cards on a phone.
  defp rows(assigns) do
    ~H"""
    <section id={@id} class="mt-6">
      <h2 class="text-title-md">{@title}</h2>
      <table class="mt-2 hidden w-full text-body-md sm:table">
        <thead>
          <tr class="border-b border-outline-variant text-on-surface-variant">
            <th class="py-2 pr-3 text-left font-normal">Nama</th>
            <th class="px-3 py-2 text-right font-normal">Transaksi</th>
            <th class="px-3 py-2 text-right font-normal">Harga usaha</th>
            <th class="px-3 py-2 text-right font-normal">Modal SBI</th>
            <th class="py-2 pl-3 text-right font-normal">Untung</th>
          </tr>
        </thead>
        <tbody class="divide-y divide-outline-variant tabular-nums">
          <tr :for={{name, row} <- @rows}>
            <td class="!whitespace-normal py-2 pr-3 [overflow-wrap:anywhere]">{name}</td>
            <td class="px-3 py-2 text-right">{row.count}</td>
            <td class="whitespace-nowrap px-3 py-2 text-right">{format_price(row.price)}</td>
            <td class="whitespace-nowrap px-3 py-2 text-right">{format_price(row.cost)}</td>
            <td class={["whitespace-nowrap py-2 pl-3 text-right font-medium", loss(row.profit)]}>
              {format_price(row.profit)}
            </td>
          </tr>
        </tbody>
      </table>

      <ul class="mt-2 space-y-2 sm:hidden">
        <li
          :for={{name, row} <- @rows}
          class="rounded-md3-md bg-surface-container-low px-4 py-3 text-body-md"
        >
          <div class="flex justify-between gap-3 text-title-sm">
            <span class="min-w-0 break-words">{name}</span>
            <span class={["shrink-0 tabular-nums", loss(row.profit)]}>{format_price(row.profit)}</span>
          </div>
          <p class="mt-1 text-body-sm tabular-nums text-on-surface-variant">
            {row.count} transaksi · harga usaha {format_price(row.price)} · modal {format_price(row.cost)}
          </p>
        </li>
      </ul>
    </section>
    """
  end

  defp named(rows), do: Enum.map(rows, &{&1.name, &1})

  defp labelled(rows) do
    labels = Map.new(Services.categories())
    Enum.map(rows, &{Map.get(labels, &1.category, &1.category), &1})
  end

  defp loss(amount), do: Decimal.negative?(amount) && "text-error"
end
