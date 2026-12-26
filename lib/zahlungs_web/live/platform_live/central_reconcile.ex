defmodule ZahlungsWeb.PlatformLive.CentralReconcile do
  @moduledoc """
  The platform operator's "Rekonsiliasi SBI": the central services of every
  organization against SBI's history of one day
  (`Zahlungs.Services.CentralDesk.reconcile/3`). SBI is asked only by Cocokkan
  and by a row's own button, which never sends a payment. A status is changed
  through the popup of `ZahlungsWeb.CentralAction`.
  """
  use ZahlungsWeb, :live_view

  alias Zahlungs.{LocalTime, Services}
  alias Zahlungs.Services.CentralDesk
  alias ZahlungsWeb.{CentralAction, ReconcileRows}

  @errors %{
    no_account: "Isi akun SBI dulu.",
    unsupported: "Rekonsiliasi hanya untuk akun SBI.",
    unavailable: "Riwayat SBI belum bisa diambil, coba lagi.",
    credentials: "Kredensial SBI tidak bisa dibaca. Isi ulang di halaman Akun SBI.",
    future_date: "Tanggal tidak valid atau belum terjadi.",
    not_platform_admin: "Hanya pengelola yang bisa mencocokkan."
  }

  @impl true
  def mount(params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "Rekonsiliasi SBI", asking?: false)
     |> assign(date: params["tanggal"] |> asked_date() |> Date.to_iso8601())
     |> assign(max_date: Date.to_iso8601(LocalTime.today()))
     |> clear()
     |> CentralAction.init()}
  end

  # The day the address asks for (Laporan untung links to one), else yesterday.
  defp asked_date(text) do
    with true <- is_binary(text),
         {:ok, date} <- Date.from_iso8601(text),
         do: date,
         else: (_ -> Date.add(LocalTime.today(), -1))
  end

  defp clear(socket), do: assign(socket, rows: nil, summary: nil, error: nil, kind_filter: nil)

  @impl true
  def handle_event("reconcile", _params, %{assigns: %{asking?: true}} = socket),
    do: {:noreply, socket}

  # In a task: a busy day is many pages of history.
  def handle_event("reconcile", params, socket) do
    operator = socket.assigns.current_user
    text = to_string(params["date"])
    socket = socket |> clear() |> CentralAction.close() |> assign(:date, text)

    case Date.from_iso8601(text) do
      {:ok, date} ->
        {:noreply,
         socket
         |> assign(:asking?, true)
         |> start_async(:reconcile, fn -> CentralDesk.reconcile(operator, date) end)}

      _ ->
        {:noreply, failed(socket, :future_date)}
    end
  end

  def handle_event("filter_kind", params, socket) do
    %{kind_filter: active, summary: summary} = socket.assigns

    {:noreply,
     assign(socket, :kind_filter, ReconcileRows.filter(active, params["kind"], summary))}
  end

  def handle_event("recheck", params, socket) do
    rows = socket.assigns.rows

    with {:ok, i} <- ReconcileRows.index(rows, params["index"]),
         %{ours: %{}} = row <- Enum.at(rows, i) do
      case CentralDesk.recheck_row(socket.assigns.current_user, row) do
        {:ok, row} ->
          rows = List.replace_at(rows, i, row)
          {:noreply, socket |> show(rows) |> put_flash(:info, recheck_message(row))}

        {:error, _reason} ->
          {:noreply, put_flash(socket, :error, "Baris ini tidak bisa diperiksa ulang.")}
      end
    else
      _ -> {:noreply, socket}
    end
  end

  # This page doesn't follow changes: a row whose action is gone is read again.
  def handle_event("act", params, socket) do
    case CentralAction.open(socket, params["id"], params["action"]) do
      %{assigns: %{acting: nil}} = socket -> {:noreply, reload(socket, params["id"])}
      socket -> {:noreply, socket}
    end
  end

  def handle_event("cancel_act", _params, socket), do: {:noreply, CentralAction.close(socket)}

  def handle_event("confirm_act", _params, %{assigns: %{acting: nil}} = socket),
    do: {:noreply, socket}

  def handle_event("confirm_act", params, socket) do
    id = socket.assigns.acting.service.id

    case CentralAction.confirm(socket, params) do
      {:done, _service, socket} -> {:noreply, reload(socket, id)}
      {:stay, %{assigns: %{acting: nil}} = socket} -> {:noreply, reload(socket, id)}
      {:stay, socket} -> {:noreply, socket}
    end
  end

  # The row of a service as the database has it now, against the same history.
  defp reload(%{assigns: %{rows: nil}} = socket, _id), do: socket

  defp reload(socket, id) do
    operator = socket.assigns.current_user

    rows =
      Enum.map(socket.assigns.rows, fn
        %{ours: %{id: ^id}} = row ->
          case CentralDesk.reload_row(operator, row) do
            {:ok, fresh} -> fresh
            {:error, _reason} -> row
          end

        row ->
          row
      end)

    show(socket, rows)
  end

  defp show(socket, rows),
    do: assign(socket, rows: rows, summary: summary(rows))

  # The central report always counts its own kind, also at 0.
  defp summary(rows) do
    rows
    |> Services.reconciliation_summary()
    |> Map.update!(:counts, &Map.put_new(&1, :own_account, 0))
  end

  @impl true
  def handle_async(:reconcile, result, socket) do
    socket = assign(socket, :asking?, false)

    {:noreply,
     case result do
       {:ok, {:ok, %{rows: rows}}} -> show(socket, rows)
       {:ok, {:error, reason}} -> failed(socket, reason)
       {:exit, _reason} -> failed(socket, :unavailable)
     end}
  end

  defp failed(socket, reason), do: assign(socket, :error, Map.fetch!(@errors, reason))

  defp recheck_message(%{kind: :matched}), do: "Sudah cocok dengan SBI."

  defp recheck_message(%{in_review?: true}),
    do: "Jawaban SBI bertentangan. Putuskan di baris ini."

  defp recheck_message(_row), do: "SBI belum memberi jawaban yang cocok, coba lagi."

  @impl true
  def render(assigns) do
    ~H"""
    <div class="md3 -m-6 rounded-xl bg-surface p-4 text-on-surface sm:p-6">
      <.md_button variant="text" navigate={~p"/platform/services/transactions"} class="-ml-3">
        <:icon><.md_icon name="arrow_back" class="size-5" /></:icon>
        Transaksi
      </.md_button>
      <h1 class="mt-2 text-title-lg">Rekonsiliasi SBI</h1>
      <p class="mt-1 max-w-xl text-body-md text-on-surface-variant">
        Cocokkan layanan pusat semua usaha dengan riwayat SBI satu hari.
      </p>

      <form
        id="central-reconcile-form"
        phx-submit="reconcile"
        class="mt-4 flex flex-wrap items-end gap-3"
      >
        <.md_text_field type="date" name="date" value={@date} max={@max_date} label="Tanggal" required />
        <.md_button type="submit" disabled={@asking?}>Cocokkan</.md_button>
      </form>

      <p :if={@asking?} role="status" class="mt-4 text-body-md text-on-surface-variant">
        Mengambil riwayat dari SBI. Bisa sampai beberapa menit.
      </p>
      <p :if={@error} role="alert" class="mt-4 text-body-md text-error">{@error}</p>

      <ReconcileRows.report
        :let={{row, index}}
        :if={@rows}
        rows={@rows}
        summary={@summary}
        active={@kind_filter}
      >
        <ReconcileRows.row row={row} index={index} organization={organization(row)}>
          <:actions :if={row.ours}>
            <.md_button
              :if={ask?(row)}
              variant="tonal"
              type="button"
              phx-click={JS.push("recheck", value: %{index: index})}
              phx-disable-with="Menanyakan SBI..."
            >
              Cek status SBI
            </.md_button>
            <CentralAction.buttons service={row.ours} />
          </:actions>
        </ReconcileRows.row>
      </ReconcileRows.report>

      <CentralAction.popup :if={@acting} acting={@acting} />
    </div>
    """
  end

  defp organization(%{ours: nil}), do: nil
  defp organization(%{ours: service}), do: service.store.organization.name

  # Worth asking again: anything not agreed on. A cost that differs is put right
  # by SBI's answer.
  defp ask?(%{in_review?: true}), do: false
  defp ask?(%{kind: :matched}), do: false
  defp ask?(%{ours: service}), do: service.sent_at != nil
end
