defmodule ZahlungsWeb.CentralAction do
  @moduledoc """
  The popup in which the platform operator settles, reviews or corrects a
  central service (`Zahlungs.Services.CentralDesk.act/4`), shared by the
  operator's Transaksi and Rekonsiliasi pages. It tells what happens to the
  organization's balance and the customer's money before anything is done.

  The state is one assign, `:acting`: nil, or the service, the action, its
  effect, and what was typed. The pages forward three events here: `act` (`id`,
  `action`), `cancel_act` and `confirm_act`.
  """
  use Phoenix.Component

  import Phoenix.LiveView, only: [put_flash: 3]
  import ZahlungsWeb.CoreComponents, only: [format_price: 1]

  alias Phoenix.LiveView.JS
  alias Zahlungs.Services.CentralDesk
  alias ZahlungsWeb.{MdComponents, ServiceCorrection}

  @changed "Status transaksi sudah berubah."

  @doc "The page starts without a popup."
  def init(socket), do: assign(socket, :acting, nil)

  @doc """
  Opens the popup. A service that no longer has the action says so; an unknown
  service or action does nothing.
  """
  def open(socket, id, action) do
    operator = socket.assigns.current_user

    with true <- known?(action),
         {:ok, service} <- CentralDesk.get(operator, id) do
      if action in CentralDesk.actions(service) do
        {:ok, effect} = CentralDesk.effect(operator, service, action)

        assign(socket, :acting, %{
          service: service,
          action: action,
          effect: effect,
          error: nil,
          reason: "",
          token_sn: ""
        })
      else
        socket |> init() |> put_flash(:error, @changed)
      end
    else
      _ -> init(socket)
    end
  end

  @doc "Closes the popup."
  def close(socket), do: init(socket)

  @doc """
  Does it, once: `{:done, service, socket}`, or `{:stay, socket}` when nothing
  was done (no popup open, something to fill in, or the service has changed).
  """
  def confirm(%{assigns: %{acting: nil}} = socket, _params), do: {:stay, socket}

  def confirm(%{assigns: %{acting: acting}} = socket, params) do
    typed = %{reason: params["reason"] || "", token_sn: params["token_sn"] || ""}

    %{service: seen, action: action} = acting

    case CentralDesk.act(socket.assigns.current_user, seen.id, action, params, seen) do
      {:ok, service} ->
        {:done, service, socket |> close() |> put_flash(:info, done(acting))}

      {:error, error} when error in [:reason_required, :invalid_token_sn] ->
        {:stay,
         assign(socket, :acting, acting |> Map.merge(typed) |> Map.put(:error, error(error)))}

      {:error, error} ->
        {:stay, socket |> close() |> put_flash(:error, error(error))}
    end
  end

  defp known?(action),
    do: action in ~w(refund accept keep mark_success mark_failed correct_failed correct_success)

  defp done(%{effect: %{refund?: true}}),
    do: "Status menjadi Gagal. Saldo usaha kembali, uang pelanggan menunggu kasir."

  defp done(%{action: "keep"}), do: "Status dibiarkan."
  defp done(_success), do: "Status menjadi Berhasil."

  defp error(:reason_required), do: "Alasan wajib diisi (maks. 200 karakter)."
  defp error(:invalid_token_sn), do: "SN terlalu panjang (maks. 64 karakter)."
  defp error(:not_platform_admin), do: "Hanya pengelola yang bisa mengubah status."
  defp error(_changed), do: @changed

  @doc "What a button for `action` says on a service's row."
  def button_label("refund", _service), do: "Jadikan gagal"
  def button_label("accept", _service), do: "Jadikan berhasil"
  def button_label("keep", %{status: "success"}), do: "Biarkan berhasil"
  def button_label("keep", _service), do: "Biarkan gagal"
  def button_label("mark_success", _service), do: "Tandai berhasil"
  def button_label("mark_failed", _service), do: "Tandai gagal"
  def button_label(_correction, _service), do: "Koreksi status"

  # In the popup a correction says which way it goes.
  defp title("correct_failed", _service), do: "Jadikan gagal"
  defp title("correct_success", _service), do: "Jadikan berhasil"
  defp title(action, service), do: button_label(action, service)

  defp reason?(action), do: action in ~w(mark_failed correct_failed correct_success)
  defp token_sn?(action), do: action in ~w(mark_success correct_success)

  attr :service, :map, required: true

  @doc "The buttons of `CentralDesk.actions/1` for a service."
  def buttons(assigns) do
    ~H"""
    <MdComponents.md_button
      :for={action <- CentralDesk.actions(@service)}
      variant="outlined"
      type="button"
      phx-click={JS.push("act", value: %{id: @service.id, action: action})}
    >
      {button_label(action, @service)}
    </MdComponents.md_button>
    """
  end

  attr :acting, :map, required: true

  def popup(assigns) do
    %{service: service, action: action} = assigns.acting

    assigns =
      assign(assigns,
        service: service,
        organization: service.store.organization.name,
        effect: assigns.acting.effect,
        title: title(action, service),
        to: CentralDesk.target(action, service),
        reason?: reason?(action),
        token_sn?: token_sn?(action)
      )

    ~H"""
    <MdComponents.md_dialog id="central-action" show on_cancel={JS.push("cancel_act")}>
      <:title>{@title}</:title>

      <dl class="mt-3 space-y-1 text-body-md">
        <.fact label="Usaha">{@organization}</.fact>
        <.fact label="Produk">{@service.product_name}</.fact>
        <.fact label="Nomor pelanggan">{@service.customer_ref}</.fact>
        <.fact label="Kode">{@service.code}</.fact>
        <.fact label="Status">
          <ServiceCorrection.status_badge status={@service.status} />
          <span :if={@to != @service.status}>
            → <ServiceCorrection.status_badge status={@to} />
          </span>
        </.fact>
      </dl>

      <div
        id="central-action-money"
        class="mt-3 space-y-1 rounded-md3-sm bg-warning-container px-3 py-2 text-body-md text-on-warning-container"
      >
        <p :if={@effect.wallet == :returned}>
          Saldo usaha {format_price(@effect.amount)} kembali ke {@organization}.
        </p>
        <p :if={@effect.wallet == :cut}>
          Saldo usaha {@organization} dipotong {format_price(@effect.amount)} lagi.
          <span :if={Decimal.negative?(@effect.balance_after)}>
            Saldonya menjadi −{format_price(Decimal.abs(@effect.balance_after))}.
          </span>
        </p>
        <p :if={@effect.wallet == :none}>Saldo usaha tidak berubah.</p>
        <p :if={@effect.refund? or waits?(@acting)}>
          Uang pelanggan {format_price(@service.price)} menunggu dikembalikan kasir.
        </p>
      </div>

      <p :if={unsent?(@service)} class="mt-3 text-body-md text-warning">
        Belum terkirim ke SBI. Setelah ditandai, layanan ini tidak akan dikirim lagi.
      </p>

      <form id="central-action-form" phx-submit="confirm_act" class="mt-4 space-y-3">
        <MdComponents.md_text_field
          :if={@token_sn?}
          name="token_sn"
          value={@acting.token_sn}
          label="SN / token (opsional)"
          maxlength="64"
          autocomplete="off"
        />
        <MdComponents.md_text_field
          :if={@reason?}
          type="textarea"
          name="reason"
          value={@acting.reason}
          label="Alasan"
          supporting="Terlihat oleh usaha"
          maxlength="200"
          rows="2"
          required
        />
        <p :if={@acting.error} role="alert" class="text-body-sm text-error">{@acting.error}</p>
      </form>

      <:actions>
        <MdComponents.md_button variant="text" type="button" phx-click="cancel_act">
          Batal
        </MdComponents.md_button>
        <MdComponents.md_button
          variant={if @effect.refund?, do: "danger", else: "filled"}
          type="submit"
          form="central-action-form"
          phx-disable-with="Menyimpan..."
        >
          {@title}
        </MdComponents.md_button>
      </:actions>
    </MdComponents.md_dialog>
    """
  end

  defp unsent?(service), do: service.status == "processing" and is_nil(service.sent_at)

  # A failure left a failure, its money not handed back yet.
  defp waits?(%{action: "keep", service: %{status: "failed", refunded_at: nil}}), do: true
  defp waits?(_acting), do: false

  attr :label, :string, required: true
  slot :inner_block, required: true

  defp fact(assigns) do
    ~H"""
    <div class="flex justify-between gap-4">
      <dt class="text-on-surface-variant">{@label}</dt>
      <dd class="min-w-0 break-words text-right">{render_slot(@inner_block)}</dd>
    </div>
    """
  end
end
