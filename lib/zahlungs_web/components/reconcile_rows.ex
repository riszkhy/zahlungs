defmodule ZahlungsWeb.ReconcileRows do
  @moduledoc """
  A reconciliation report on screen (`Zahlungs.Services.Reconciliation`): its
  kinds, the chips that filter them, and the rows. Shared by an admin's page of
  one deposit account and the platform operator's page of central services;
  what may be done with a row is the page's (`row/1`'s `actions` slot).
  """
  use Phoenix.Component

  import ZahlungsWeb.CoreComponents, only: [format_price: 1]

  alias Zahlungs.LocalTime

  # Each kind as the admin sees it, most dangerous first: the order of the
  # chips and the rows. `button` is the row's main button (asks SBI again);
  # a conflict's main button is Koreksi status instead (see `row_card/1`).
  @kinds_ui [
    conflict: %{
      label: "Bertentangan",
      tone: :red,
      hint:
        "Zahlungs dan SBI sama-sama final tapi berbeda. Samakan dengan SBI; cek status dulu bila ragu.",
      button: nil
    },
    theirs_only: %{
      label: "Hanya di SBI",
      tone: :red,
      hint: "SBI memotong saldo, tapi transaksinya tidak ada di akun ini. Tanyakan ke SBI.",
      button: nil
    },
    follow: %{
      label: "Belum final di Zahlungs",
      tone: :amber,
      hint: "SBI sudah final, Zahlungs masih Diproses.",
      button: "Ikuti SBI"
    },
    ours_only: %{
      label: "Hanya di Zahlungs",
      tone: :amber,
      hint: "Terkirim, tapi tidak ada di riwayat SBI.",
      button: "Cek status"
    },
    pending_there: %{
      label: "Belum final di SBI",
      tone: :amber,
      hint: "SBI belum memberi status akhir.",
      button: "Cek status"
    },
    cost_diff: %{
      label: "Selisih modal",
      tone: :amber,
      hint: "Status sama, modal Zahlungs beda dengan potongan SBI.",
      button: nil
    },
    own_account: %{
      label: "Lewat akun usaha",
      tone: :gray,
      hint: "Dijual sebuah usaha lewat akun depositnya sendiri, dengan akun SBI yang sama.",
      button: nil
    },
    matched: %{label: "Cocok", tone: :green, hint: nil, button: nil}
  ]

  @kind_order @kinds_ui |> Keyword.keys() |> Enum.with_index() |> Map.new()

  @doc "The kind's label, hint, tone and main button's text."
  def ui(kind), do: Keyword.fetch!(@kinds_ui, kind)

  @doc """
  The filter after a click on the chip `text`: that kind, or nil to clear the
  active one. An unknown kind, or one without rows, changes nothing.
  """
  def filter(active, text, %{counts: counts}) do
    case Enum.find(@kinds_ui, fn {kind, _ui} -> Atom.to_string(kind) == text end) do
      {^active, _ui} -> nil
      {kind, _ui} -> if Map.get(counts, kind, 0) > 0, do: kind, else: active
      nil -> active
    end
  end

  def filter(active, _text, _no_report), do: active

  @doc "The index the browser sent back, `{:ok, i}` when it is one of `rows`."
  def index(rows, i) when is_list(rows) and is_integer(i) and i >= 0 and i < length(rows),
    do: {:ok, i}

  def index(rows, text) when is_binary(text) do
    case Integer.parse(text) do
      {i, ""} -> index(rows, i)
      _ -> :error
    end
  end

  def index(_rows, _index), do: :error

  attr :rows, :list, required: true
  attr :summary, :map, required: true
  attr :active, :atom, default: nil
  slot :inner_block, required: true, doc: "one shown row, given `{row, index}`"

  @doc "The whole report: chips (event `filter_kind`), totals and the rows shown."
  def report(assigns) do
    assigns =
      assign(assigns,
        visible: assigns.rows |> indexed() |> visible(assigns.active),
        kinds_ui:
          Enum.filter(@kinds_ui, fn {k, _ui} -> Map.has_key?(assigns.summary.counts, k) end)
      )

    ~H"""
    <section class="mt-6 space-y-4">
      <div class="flex flex-wrap gap-2 text-sm">
        <button
          :for={{kind, ui} <- @kinds_ui}
          type="button"
          phx-click="filter_kind"
          phx-value-kind={kind}
          disabled={@summary.counts[kind] == 0 and @active != kind}
          aria-pressed={to_string(@active == kind)}
          class={[
            "rounded-full border px-3 py-1",
            tone_classes(ui.tone),
            @summary.counts[kind] == 0 && "opacity-50",
            @active == kind && "ring-2 ring-offset-1"
          ]}
        >
          {ui.label} <strong>{@summary.counts[kind]}</strong>
        </button>
      </div>
      <dl class="flex flex-wrap gap-x-6 gap-y-1 text-sm">
        <div><dt class="inline text-gray-600">Selisih modal</dt> <dd class="inline font-medium">{format_price(@summary.cost_difference)}</dd></div>
        <div><dt class="inline text-gray-600">Potongan tanpa transaksi Zahlungs</dt> <dd class="inline font-medium">{format_price(@summary.theirs_only_total)}</dd></div>
      </dl>

      <p :if={@rows == []} class="text-sm text-gray-600">Tidak ada transaksi pada tanggal ini.</p>

      <p :if={@rows != [] and is_nil(@active) and Enum.all?(@rows, &(&1.kind == :matched))} class="text-sm text-gray-600">
        Semua transaksi cocok dengan SBI.
      </p>
      <p :if={@active && @visible == []} class="text-sm text-gray-600">
        Tidak ada lagi baris {ui(@active).label}.
      </p>

      <ul class="space-y-3">
        <%= for shown <- @visible do %>
          {render_slot(@inner_block, shown)}
        <% end %>
      </ul>
    </section>
    """
  end

  attr :row, :map, required: true
  attr :index, :integer, required: true
  attr :organization, :string, default: nil
  slot :actions, doc: "the row's buttons"

  def row(assigns) do
    row = assigns.row

    assigns =
      assign(assigns,
        ui: ui(row.kind),
        differs?: row.kind != :own_account and not same_status?(row.ours, row.theirs),
        cost_note: cost_note(row)
      )

    ~H"""
    <li
      id={"reconcile-row-#{@index}"}
      class={["rounded-lg border border-l-4 border-gray-200 p-4", edge_class(@ui.tone)]}
    >
      <div class="flex flex-wrap items-center justify-between gap-2">
        <div class="flex flex-wrap items-center gap-2">
          <span class={["rounded border px-2 py-0.5 text-xs font-medium", tone_classes(@ui.tone)]}>
            {@ui.label}
          </span>
          <span :if={@row.in_review?} class="rounded bg-amber-100 px-2 py-0.5 text-xs font-medium text-amber-800">Sedang ditinjau</span>
        </div>
        <span class="text-sm text-gray-500">{time(@row)}</span>
      </div>
      <p class="mt-2 min-w-0 break-words font-medium">{(@row.ours && @row.ours.code) || @row.ref || "Tanpa ref"}</p>
      <p :if={@organization} class="min-w-0 break-words text-sm font-medium">{@organization}</p>
      <p :if={@row.ours && @row.ref} class="min-w-0 break-words text-xs text-gray-500">{@row.ref}</p>
      <p class="min-w-0 break-words text-sm text-gray-600">{product(@row)} · {customer(@row)}</p>
      <p :if={@ui.hint} class="mt-1 text-sm">{@ui.hint}</p>
      <dl class="mt-2 grid grid-cols-2 gap-x-4 gap-y-1 text-sm">
        <div class="min-w-0"><dt class="text-gray-500">Di Zahlungs</dt><dd class={@differs? && "font-semibold text-red-700"}>{ours_status(@row.ours)}</dd></div>
        <div class="min-w-0"><dt class="text-gray-500">Di SBI</dt><dd class={@differs? && "font-semibold text-red-700"}>{theirs_status(@row.theirs)}</dd></div>
        <div class="min-w-0"><dt class="text-gray-500">Modal</dt><dd>{money(@row.our_cost)}</dd></div>
        <div class="min-w-0">
          <dt class="text-gray-500">Potongan SBI</dt>
          <dd>{money(@row.theirs && @row.theirs.cost)}</dd>
          <dd :if={@cost_note} class="text-xs text-red-700">{@cost_note}</dd>
        </div>
      </dl>
      <div :if={@actions != []} class="mt-3 flex flex-wrap gap-2 empty:hidden">{render_slot(@actions)}</div>
    </li>
    """
  end

  # The rows with their index in `@rows` (what the buttons send), most
  # dangerous kind first; within a kind, the order `Services.reconcile` gave.
  defp indexed(rows),
    do: rows |> Enum.with_index() |> Enum.sort_by(fn {row, i} -> {@kind_order[row.kind], i} end)

  # No filter: every row that needs a hand; a filter: that kind's rows only.
  defp visible(indexed, nil),
    do: Enum.reject(indexed, fn {row, _i} -> row.kind in [:matched, :own_account] end)

  defp visible(indexed, kind), do: Enum.filter(indexed, fn {row, _i} -> row.kind == kind end)

  defp tone_classes(:red), do: "border-red-300 bg-red-50 text-red-800"
  defp tone_classes(:amber), do: "border-amber-300 bg-amber-50 text-amber-800"
  defp tone_classes(:green), do: "border-green-300 bg-green-50 text-green-800"

  defp tone_classes(:gray), do: "border-gray-300 bg-gray-50 text-gray-700"

  defp edge_class(:red), do: "border-l-red-400"
  defp edge_class(:amber), do: "border-l-amber-400"
  defp edge_class(:green), do: "border-l-green-400"

  defp edge_class(:gray), do: "border-l-gray-300"

  @doc false
  # Whether Zahlungs and SBI say the same: a refund at SBI is a failure, and
  # a side with no record never matches.
  def same_status?(nil, _theirs), do: false
  def same_status?(_ours, nil), do: false

  def same_status?(%{status: ours}, %{status: theirs}),
    do:
      {ours, theirs} in [
        {"success", :success},
        {"failed", :failed},
        {"failed", :refunded},
        {"processing", :pending}
      ]

  @doc false
  # "selisih +Rp 150": what SBI charged above (or below, with U+2212) the cost
  # recorded here; nil when a side has no cost or they agree.
  def cost_note(%{our_cost: %Decimal{} = ours, theirs: %{cost: %Decimal{} = theirs}}) do
    diff = Decimal.sub(theirs, ours)

    case Decimal.compare(diff, 0) do
      :eq -> nil
      :gt -> "selisih +" <> format_price(diff)
      :lt -> "selisih −" <> format_price(Decimal.abs(diff))
    end
  end

  def cost_note(_row), do: nil

  defp time(row) do
    case (row.ours && row.ours.inserted_at) || (row.theirs && row.theirs.at) do
      nil -> ""
      at -> at |> LocalTime.to_local() |> Calendar.strftime("%d %b %Y %H:%M")
    end
  end

  defp product(row),
    do: (row.ours && row.ours.product_name) || (row.theirs && row.theirs.product_code) || "-"

  defp customer(row),
    do: (row.ours && row.ours.customer_ref) || (row.theirs && row.theirs.customer_id) || "-"

  defp ours_status(nil), do: "Tidak ada"
  defp ours_status(%{status: "success"}), do: "Berhasil"
  defp ours_status(%{status: "failed"}), do: "Gagal"
  defp ours_status(%{status: _processing}), do: "Diproses"

  defp theirs_status(nil), do: "Tidak ada"
  defp theirs_status(%{status: :success}), do: "Berhasil"
  defp theirs_status(%{status: :failed}), do: "Gagal"
  defp theirs_status(%{status: :refunded}), do: "Refund"
  defp theirs_status(%{status: :pending}), do: "Diproses"

  defp money(nil), do: "-"
  defp money(amount), do: format_price(amount)
end
