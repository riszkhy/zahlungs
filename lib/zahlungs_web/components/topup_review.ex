defmodule ZahlungsWeb.TopupReview do
  @moduledoc """
  The platform operator's popup to decide on a top-up request, used by both
  pages of `PlatformLive.Balances`: its events (`events/0`, through
  `handle/3`) and `dialog/1`.

  Its state is one assign, `checking`: nil, or a map with the `request`, the
  organization's `balance` and the `step`: `:form` (the proof and what came
  in), `:review` (before and after) or `:reject` (the reason). Only a popup in
  review approves, not in its first moment (`:confirm_pause_ms`, a double
  click on "Lanjut"), and deciding closes it.
  """
  use ZahlungsWeb, :html

  import Phoenix.LiveView, only: [put_flash: 3]

  alias Zahlungs.{ServiceWallets, TopupRequests}
  alias ZahlungsWeb.{AmountInput, TopupRequestList}

  @events ~w(check_request change_approval review_approval back_approval confirm_approval
             start_rejection reject_request close_check)

  @doc "The events `handle/3` takes."
  def events, do: @events

  @doc "Handles one of `events/0`; returns the socket. The page reloads its lists afterwards."
  def handle("check_request", %{"id" => id}, socket) do
    case TopupRequests.get_request(socket.assigns.current_user, id) do
      {:ok, %{status: "pending"} = request} ->
        params = %{"amount" => AmountInput.show_whole(request.amount), "reason" => ""}

        assign(socket, :checking, %{
          step: :form,
          request: request,
          balance: ServiceWallets.balance(request.organization_id),
          params: params,
          errors: %{}
        })

      {:ok, _decided} ->
        close(socket, :not_pending)

      {:error, reason} ->
        close(socket, reason)
    end
  end

  # Only the step on screen is closed: the other one's dialog, still fading
  # out, takes a click as one outside it.
  def handle("close_check", %{"step" => step}, socket) do
    checking = socket.assigns.checking
    if checking && to_string(checking.step) == step, do: close(socket), else: socket
  end

  def handle(event, params, %{assigns: %{checking: %{step: step} = checking}} = socket),
    do: step(step, event, params, checking, socket)

  # The popup is closed.
  def handle(_event, _params, socket), do: socket

  defp step(:form, "change_approval", %{"approval" => params}, checking, socket),
    do: assign(socket, :checking, %{checking | params: params})

  defp step(:form, "review_approval", %{"approval" => params}, checking, socket) do
    checking = %{checking | params: params}

    checking =
      case check(checking.request, params) do
        {:ok, amount} ->
          Map.merge(checking, %{step: :review, amount: amount, errors: %{}, shown_at: now_ms()})

        {:error, errors} ->
          %{checking | errors: errors}
      end

    assign(socket, :checking, checking)
  end

  defp step(:form, "start_rejection", _params, checking, socket) do
    checking = %{checking | step: :reject, params: Map.put(checking.params, "reason", "")}
    assign(socket, :checking, %{checking | errors: %{}})
  end

  defp step(step, "back_approval", _params, checking, socket) when step in [:review, :reject],
    do: assign(socket, :checking, %{checking | step: :form, errors: %{}})

  defp step(:review, "confirm_approval", _params, checking, socket) do
    if now_ms() - checking.shown_at < Application.get_env(:zahlungs, :confirm_pause_ms, 500),
      do: socket,
      else: approve(socket, checking)
  end

  defp step(:reject, "reject_request", %{"reason" => reason}, checking, socket) do
    user = socket.assigns.current_user

    case TopupRequests.reject(user, checking.request.id, reason) do
      {:ok, _request} ->
        socket |> close() |> put_flash(:info, "Pengajuan #{name(checking)} ditolak.")

      {:error, :reason_required} ->
        reject_error(socket, checking, reason, ["isi alasan penolakan"])

      {:error, %Ecto.Changeset{} = changeset} ->
        errors = translate_errors(changeset.errors, :decision_note)
        reject_error(socket, checking, reason, errors)

      {:error, reason} ->
        close(socket, reason)
    end
  end

  # An event of another step.
  defp step(_step, _event, _params, _checking, socket), do: socket

  defp approve(socket, checking) do
    %{request: request, amount: amount, params: params} = checking

    case TopupRequests.approve(socket.assigns.current_user, request.id, amount, params["reason"]) do
      {:ok, _request} ->
        message =
          "Pengajuan #{name(checking)} disetujui, saldo ditambah #{format_price(amount)}."

        socket |> close() |> put_flash(:info, message)

      {:error, reason} ->
        close(socket, reason)
    end
  end

  defp reject_error(socket, checking, reason, errors) do
    params = Map.put(checking.params, "reason", reason)
    assign(socket, :checking, %{checking | params: params, errors: %{reason: errors}})
  end

  @doc """
  Brings an open popup up to date after a change elsewhere: the balance, or a
  request that was decided meanwhile (the popup then closes, saying so).
  """
  def refresh(%{assigns: %{checking: %{request: %{id: id}} = checking}} = socket) do
    case TopupRequests.get_request(socket.assigns.current_user, id) do
      {:ok, %{status: "pending"} = request} ->
        balance = ServiceWallets.balance(request.organization_id)
        assign(socket, :checking, %{checking | request: request, balance: balance})

      {:ok, _decided} ->
        close(socket, :not_pending)

      {:error, reason} ->
        close(socket, reason)
    end
  end

  def refresh(socket), do: socket

  defp close(socket), do: assign(socket, :checking, nil)
  defp close(socket, reason), do: socket |> close() |> put_flash(:error, error_message(reason))

  defp error_message(:not_pending), do: "Pengajuan ini sudah diputuskan."
  defp error_message(:not_found), do: "Pengajuan tidak ditemukan."
  defp error_message(:not_active), do: "Usaha ini tidak aktif, saldonya tidak bisa ditambah."
  defp error_message(:not_platform_admin), do: "Hanya pengelola yang bisa memutuskan pengajuan."
  defp error_message(_other), do: "Belum disetujui. Periksa jumlah dan alasannya."

  # The amount that came in, when it and its reason are right.
  defp check(request, params) do
    with {:ok, plain} <- AmountInput.strict(params["amount"]),
         {:ok, %{amount: amount}} <-
           "topup"
           |> ServiceWallets.change_entry(%{"amount" => plain})
           |> Ecto.Changeset.apply_action(:insert) do
      reason = String.trim(params["reason"] || "")

      cond do
        reason == "" and not Decimal.equal?(amount, request.amount) ->
          {:error, %{reason: ["isi alasan bila jumlahnya diubah"]}}

        String.length(reason) > 200 ->
          {:error, %{reason: ["paling panjang 200 karakter"]}}

        true ->
          {:ok, amount}
      end
    else
      {:error, %Ecto.Changeset{errors: errors}} ->
        {:error, %{amount: translate_errors(errors, :amount)}}

      {:error, message} ->
        {:error, %{amount: [message]}}
    end
  end

  defp now_ms, do: System.monotonic_time(:millisecond)

  defp name(checking), do: checking.request.organization.name

  attr :checking, :map, required: true

  def dialog(%{checking: %{step: :form}} = assigns) do
    assigns = assign(assigns, :active?, assigns.checking.request.organization.status == "active")

    ~H"""
    <.md_dialog id="check-form-dialog" show on_cancel={JS.push("close_check", value: %{step: "form"})}>
      <:title>Pengajuan {name(@checking)}</:title>
      <.asked request={@checking.request} />
      <a
        href={~p"/platform/balance-requests/#{@checking.request.id}/proof"}
        target="_blank"
        rel="noopener"
        class="mt-3 block"
      >
        <img
          src={~p"/platform/balance-requests/#{@checking.request.id}/proof"}
          alt="Bukti transfer (berkas tidak bisa dibuka)"
          class="mx-auto max-h-72 rounded-md3-xs border border-outline-variant"
        />
      </a>
      <p
        :if={not @active?}
        class="mt-3 rounded-md3-md bg-warning-container px-4 py-2 text-body-md text-on-warning-container"
      >
        Usaha ini tidak aktif, jadi pengajuannya hanya bisa ditolak.
      </p>
      <form
        :if={@active?}
        id="approval-form"
        phx-change="change_approval"
        phx-submit="review_approval"
        class="mt-4 space-y-3"
      >
        <.md_text_field
          id="approval-amount"
          name="approval[amount]"
          value={@checking.params["amount"]}
          label="Jumlah yang masuk (Rp)"
          inputmode="numeric"
          autocomplete="off"
          phx-hook="MoneyInput"
          data-strict
          errors={@checking.errors[:amount] || []}
        />
        <.md_text_field
          id="approval-reason"
          name="approval[reason]"
          value={@checking.params["reason"]}
          label="Alasan (wajib bila jumlahnya diubah)"
          maxlength="200"
          autocomplete="off"
          errors={@checking.errors[:reason] || []}
        />
      </form>
      <:actions>
        <.md_button variant="text" type="button" phx-click="close_check" phx-value-step="form">
          Batal
        </.md_button>
        <.md_button variant="outlined" type="button" phx-click="start_rejection">Tolak</.md_button>
        <.md_button :if={@active?} type="submit" form="approval-form">Lanjut</.md_button>
      </:actions>
    </.md_dialog>
    """
  end

  def dialog(%{checking: %{step: :review}} = assigns) do
    ~H"""
    <.md_dialog
      id="check-review-dialog"
      show
      on_cancel={JS.push("close_check", value: %{step: "review"})}
    >
      <:title>Setujui pengajuan {name(@checking)}?</:title>
      <dl class="mt-4 space-y-2 text-body-lg tabular-nums">
        <div class="flex justify-between gap-4 text-on-surface-variant">
          <dt>Diajukan</dt>
          <dd>{format_price(@checking.request.amount)}</dd>
        </div>
        <div class="flex justify-between gap-4">
          <dt>Ditambahkan</dt>
          <dd class="text-title-md">{format_price(@checking.amount)}</dd>
        </div>
        <div class="flex justify-between gap-4 text-on-surface-variant">
          <dt>Saldo sebelum</dt>
          <dd>{format_price(@checking.balance)}</dd>
        </div>
        <div class="flex justify-between gap-4">
          <dt>Saldo sesudah</dt>
          <dd>{format_price(Decimal.add(@checking.balance, @checking.amount))}</dd>
        </div>
      </dl>
      <p
        :if={@checking.params["reason"] not in [nil, ""]}
        class="mt-3 break-words text-body-md text-on-surface-variant"
      >
        {@checking.params["reason"]}
      </p>
      <%!-- Batal comes first: the popup focuses it, so a stray Enter approves nothing. --%>
      <:actions>
        <.md_button variant="text" type="button" phx-click="close_check" phx-value-step="review">
          Batal
        </.md_button>
        <.md_button variant="text" type="button" phx-click="back_approval">Ubah</.md_button>
        <.md_button type="button" phx-click="confirm_approval" phx-disable-with="Mencatat...">
          Setujui
        </.md_button>
      </:actions>
    </.md_dialog>
    """
  end

  def dialog(%{checking: %{step: :reject}} = assigns) do
    ~H"""
    <.md_dialog
      id="check-reject-dialog"
      show
      on_cancel={JS.push("close_check", value: %{step: "reject"})}
    >
      <:title>Tolak pengajuan {name(@checking)}?</:title>
      <.asked request={@checking.request} />
      <form id="reject-form" phx-submit="reject_request" class="mt-4">
        <.md_text_field
          id="reject-reason"
          name="reason"
          value={@checking.params["reason"]}
          label="Alasan (dilihat admin usaha)"
          maxlength="200"
          autocomplete="off"
          errors={@checking.errors[:reason] || []}
        />
      </form>
      <:actions>
        <.md_button variant="text" type="button" phx-click="back_approval">Kembali</.md_button>
        <.md_button variant="danger" type="submit" form="reject-form" phx-disable-with="Mencatat...">
          Tolak pengajuan
        </.md_button>
      </:actions>
    </.md_dialog>
    """
  end

  attr :request, :map, required: true

  defp asked(assigns) do
    ~H"""
    <p class="mt-3 text-title-md tabular-nums">{format_price(@request.amount)}</p>
    <p class="break-words text-body-sm text-on-surface-variant">
      {TopupRequestList.time(@request.inserted_at)}
      <span :if={@request.requested_by}>· {@request.requested_by.email}</span>
    </p>
    <p class="break-words text-body-sm text-on-surface-variant">Ke {@request.transfer_to}</p>
    <p :if={@request.note} class="mt-1 break-words text-body-md">{@request.note}</p>
    """
  end
end
