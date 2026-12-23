defmodule ZahlungsWeb.DepositLive.Reconcile do
  @moduledoc """
  Reconciling one deposit account's api services with SBI's transaction
  history for one day (`Services.reconcile/3`), admin only. SBI is asked only
  when the admin presses Cocokkan, never on opening the page. A row's button
  asks SBI about that service again (`Services.recheck_row/2`, which never
  sends a payment) and updates that row only. An admin may also correct a
  row's service by hand (`ZahlungsWeb.ServiceCorrection`), without asking SBI.
  """
  use ZahlungsWeb, :live_view

  alias Zahlungs.{Deposits, LocalTime, Services}
  alias Zahlungs.Services.Reconciliation
  alias ZahlungsWeb.{ReconcileRows, ServiceCorrection}

  @errors %{
    unsupported: "Rekonsiliasi hanya untuk akun api SBI.",
    unavailable: "Riwayat SBI belum bisa diambil, coba lagi.",
    credentials: "Kredensial penyedia tidak bisa dibaca. Isi ulang di halaman akun deposit.",
    future_date: "Tanggal tidak valid atau belum terjadi.",
    not_admin: "Hanya admin yang bisa mencocokkan."
  }

  @impl true
  def mount(%{"id" => id}, _session, socket) do
    {:ok,
     socket
     |> assign(:page_title, "Rekonsiliasi")
     |> assign(:account, Deposits.get_account!(id))
     |> assign(:date, Date.to_iso8601(Date.add(LocalTime.today(), -1)))
     |> assign(:max_date, Date.to_iso8601(LocalTime.today()))
     |> assign(rows: nil, summary: nil, error: nil, kind_filter: nil)
     |> close_correction()}
  end

  @impl true
  def handle_event("reconcile", %{"date" => text}, socket) do
    admin = socket.assigns.current_user
    socket = assign(socket, date: text, rows: nil, summary: nil, error: nil, kind_filter: nil)

    result =
      case Date.from_iso8601(to_string(text)) do
        {:ok, date} -> Services.reconcile(admin, socket.assigns.account, date)
        _ -> {:error, :future_date}
      end

    case result do
      {:ok, %{rows: rows, summary: summary}} ->
        {:noreply, assign(socket, rows: rows, summary: summary)}

      {:error, reason} ->
        {:noreply, assign(socket, :error, Map.fetch!(@errors, reason))}
    end
  end

  # A chip shows its kind only; the active chip again shows every row that
  # needs a hand.
  def handle_event("filter_kind", %{"kind" => text}, socket) do
    %{kind_filter: active, summary: summary} = socket.assigns
    {:noreply, assign(socket, :kind_filter, ReconcileRows.filter(active, text, summary))}
  end

  def handle_event("filter_kind", _params, socket), do: {:noreply, socket}

  def handle_event("review_correction", %{"index" => index}, socket) do
    with rows when is_list(rows) <- socket.assigns.rows,
         {:ok, i} <- ReconcileRows.index(rows, index),
         %{ours: %{} = transaction} <- Enum.at(rows, i),
         true <- ServiceCorrection.button?(socket.assigns.current_user, transaction) do
      {:noreply,
       socket |> close_correction() |> assign(:correcting, %{index: i, transaction: transaction})}
    else
      _ -> {:noreply, socket}
    end
  end

  def handle_event("cancel_correction", _params, socket),
    do: {:noreply, close_correction(socket)}

  # Only while the popup is open: a second click on the way does nothing.
  def handle_event("confirm_correction", _params, %{assigns: %{correcting: nil}} = socket),
    do: {:noreply, socket}

  def handle_event("confirm_correction", params, socket) do
    %{index: i, transaction: transaction} = socket.assigns.correcting
    reason = params["reason"] || ""
    token_sn = params["token_sn"] || ""

    result =
      Services.correct_status(
        socket.assigns.current_user,
        transaction,
        ServiceCorrection.target(transaction),
        reason,
        token_sn: token_sn
      )

    {kind, text} = ServiceCorrection.message(result)

    case result do
      {:ok, corrected} ->
        rows = socket.assigns.rows

        rows =
          List.replace_at(rows, i, Reconciliation.classify(corrected, Enum.at(rows, i).theirs))

        {:noreply,
         socket
         |> close_correction()
         |> assign(rows: rows, summary: Services.reconciliation_summary(rows))
         |> put_flash(kind, text)}

      {:error, error} ->
        if ServiceCorrection.keep_open?(error) do
          {:noreply,
           assign(socket,
             correction_error: text,
             correction_reason: reason,
             correction_token_sn: token_sn
           )}
        else
          {:noreply, socket |> close_correction() |> put_flash(kind, text)}
        end
    end
  end

  def handle_event("recheck", %{"index" => index}, socket) do
    with rows when is_list(rows) <- socket.assigns.rows,
         {:ok, i} <- ReconcileRows.index(rows, index),
         %{ours: %{}} = row <- Enum.at(rows, i) do
      case Services.recheck_row(socket.assigns.current_user, row) do
        {:ok, row} ->
          rows = List.replace_at(rows, i, row)

          {:noreply,
           socket
           |> assign(rows: rows, summary: Services.reconciliation_summary(rows))
           |> put_flash(:info, recheck_message(row))}

        {:error, _reason} ->
          {:noreply, put_flash(socket, :error, "Baris ini tidak bisa diperiksa ulang.")}
      end
    else
      _ -> {:noreply, socket}
    end
  end

  defp close_correction(socket),
    do:
      assign(socket,
        correcting: nil,
        correction_error: nil,
        correction_reason: "",
        correction_token_sn: ""
      )

  defp recheck_message(%{kind: :matched}), do: "Sudah cocok dengan SBI."

  defp recheck_message(%{in_review?: true}),
    do: "Masuk Peninjauan. Putuskan di halaman akun deposit."

  defp recheck_message(_row), do: "SBI belum menjawab, coba lagi."

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      Rekonsiliasi
      <:subtitle>{@account.name} · cocokkan layanan dengan riwayat SBI satu hari.</:subtitle>
      <:actions>
        <.link navigate={~p"/admin/deposits/#{@account}"} class="chip">Kembali</.link>
      </:actions>
    </.header>

    <form phx-submit="reconcile" class="mt-6 flex flex-wrap items-end gap-3">
      <label class="block text-sm">
        Tanggal
        <input type="date" name="date" value={@date} max={@max_date} required class="form-control" />
      </label>
      <.button phx-disable-with="Mencocokkan...">Cocokkan</.button>
    </form>

    <p :if={@error} class="mt-4 text-sm text-red-600">{@error}</p>

    <ReconcileRows.report
      :let={{row, index}}
      :if={@rows}
      rows={@rows}
      summary={@summary}
      active={@kind_filter}
    >
      <.row_card row={row} index={index} user={@current_user} />
    </ReconcileRows.report>

    <ServiceCorrection.popup
      :if={@correcting}
      transaction={@correcting.transaction}
      error={@correction_error}
      reason={@correction_reason}
      token_sn={@correction_token_sn}
    />
    """
  end

  attr :row, :map, required: true
  attr :index, :integer, required: true
  attr :user, :map, required: true

  defp row_card(assigns) do
    row = assigns.row
    actionable? = row.ours != nil and not row.in_review?
    correct? = row.ours != nil and ServiceCorrection.button?(assigns.user, row.ours)

    assigns =
      assign(assigns,
        conflict?: row.kind == :conflict,
        recheck: if(actionable?, do: ReconcileRows.ui(row.kind).button),
        correct?: correct?,
        check_sbi?: actionable? and row.kind == :conflict
      )

    ~H"""
    <ReconcileRows.row row={@row} index={@index}>
      <:actions :if={@recheck || @correct? || @check_sbi?}>
        <%= if @conflict? do %>
          <.button :if={@correct?} type="button" phx-click="review_correction" phx-value-index={@index}>
            Koreksi status
          </.button>
          <button :if={@check_sbi?} type="button" phx-click="recheck" phx-value-index={@index} phx-disable-with="Menanyakan SBI..." class="chip">
            Cek status SBI
          </button>
        <% else %>
          <.button :if={@recheck} type="button" phx-click="recheck" phx-value-index={@index} phx-disable-with="Menanyakan SBI...">
            {@recheck}
          </.button>
          <button :if={@correct?} type="button" phx-click="review_correction" phx-value-index={@index} class="chip">
            Koreksi status
          </button>
        <% end %>
      </:actions>
    </ReconcileRows.row>
    """
  end

  @doc false
  defdelegate same_status?(ours, theirs), to: ReconcileRows

  @doc false
  # Of a deposit account's row: what it is compared with is the service's cost.
  def cost_note(%{ours: ours} = row),
    do: row |> Map.put_new(:our_cost, ours && ours.cost) |> ReconcileRows.cost_note()
end
