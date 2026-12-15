defmodule ZahlungsWeb.PaymentMethodLive do
  @moduledoc """
  The payment methods the organization takes (`/admin/payment-methods`, admin
  only), in every store: goods, services and repayments. Cash is always on.
  """
  use ZahlungsWeb, :live_view

  alias Zahlungs.Organizations

  @hints %{
    "cash" => "Selalu aktif",
    "qris" => "Dicatat saja; uang masuk lewat QRIS toko Anda",
    "card" => "Dicatat saja, lewat mesin EDC toko Anda",
    "transfer" => "Dicatat saja",
    "credit" => "Kasbon pelanggan, hanya di Kasir. Mematikannya tidak menghapus utang yang ada."
  }

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(:page_title, "Metode pembayaran") |> load()}
  end

  # With every box empty the browser sends no "methods" at all.
  @impl true
  def handle_event("save", params, socket) do
    methods = List.wrap(params["methods"])

    case Organizations.set_payment_methods(socket.assigns.current_user, methods) do
      {:ok, _organization} ->
        {:noreply, socket |> load() |> put_flash(:info, "Metode pembayaran disimpan.")}

      {:error, :not_admin} ->
        {:noreply, put_flash(socket, :error, "Hanya admin yang bisa mengubah metode pembayaran.")}
    end
  end

  defp load(socket) do
    assign(
      socket,
      :on,
      Organizations.payment_methods(socket.assigns.current_user.organization_id)
    )
  end

  defp hint(method), do: @hints[method]

  @impl true
  def render(assigns) do
    ~H"""
    <div class="md3 -m-6 rounded-xl bg-surface p-4 text-on-surface sm:p-6">
      <h1 class="text-title-lg">Metode pembayaran</h1>
      <p class="mt-1 text-body-md text-on-surface-variant">
        Berlaku di semua cabang: Kasir, Layanan, dan pelunasan piutang.
      </p>

      <form id="payment-methods" phx-submit="save" class="mt-4 max-w-xl">
        <div class="divide-y divide-outline-variant rounded-md3-lg bg-surface-container-lowest">
          <label
            :for={{method, label} <- Organizations.all_payment_methods()}
            class={[
              "flex min-h-[64px] items-center gap-4 px-4 py-3",
              (method == "cash" && "cursor-not-allowed") || "cursor-pointer"
            ]}
          >
            <input
              type="checkbox"
              name="methods[]"
              value={method}
              checked={method in @on}
              disabled={method == "cash"}
              class="h-5 w-5 shrink-0 accent-primary"
            />
            <span class="min-w-0">
              <span class="block text-title-sm">{label}</span>
              <span class="block text-body-sm text-on-surface-variant">{hint(method)}</span>
            </span>
          </label>
        </div>

        <.md_button type="submit" phx-disable-with="Menyimpan..." class="mt-4">Simpan</.md_button>
      </form>
    </div>
    """
  end
end
