defmodule ZahlungsWeb.ProviderBalanceCard do
  @moduledoc """
  The platform operator's balance at the provider as last checked
  (`Zahlungs.CentralServices.ProviderBalance`), with "Cek sekarang": on Akun SBI
  and on their Profil. The page handles the event `"check"`.
  """
  use ZahlungsWeb, :html

  alias Zahlungs.LocalTime
  alias ZahlungsWeb.WalletLevel

  attr :status, :map, required: true, doc: "`ProviderBalance.status/1`"
  attr :class, :any, default: nil
  slot :inner_block, doc: "what the page adds below"

  def card(assigns) do
    ~H"""
    <section class={["rounded-md3-lg bg-surface-container-high p-4", @class]}>
      <div class="flex flex-wrap items-start justify-between gap-3">
        <div id="provider-balance" role="status">
          <h2 class="text-title-sm text-on-surface-variant">Saldo SBI</h2>
          <p
            :if={@status.balance}
            class={[
              "mt-1 flex flex-wrap items-center gap-2 text-headline-sm tabular-nums",
              Decimal.negative?(@status.balance) && "text-error"
            ]}
          >
            {format_price(@status.balance)}
            <WalletLevel.badge level={@status.level} />
          </p>
          <p class="mt-1 text-body-md text-on-surface-variant">
            {if @status.checked_at, do: "Dicek #{time(@status.checked_at)}", else: "Belum dicek."}
          </p>
          <div :if={@status.error} class="mt-2 text-body-md text-error">
            <p>Pengecekan terakhir gagal: {@status.error}</p>
            <p>Periksa kredensial dan alamat IP server di SBI.</p>
          </div>
        </div>
        <.md_button
          variant="outlined"
          type="button"
          phx-click="check"
          phx-disable-with="Menghubungi SBI..."
        >
          Cek sekarang
        </.md_button>
      </div>
      {render_slot(@inner_block)}
    </section>
    """
  end

  @doc "What to say when `ProviderBalance` refuses."
  def refused(:no_account), do: "Isi akun SBI dulu."
  def refused(:not_platform_admin), do: "Hanya pengelola yang bisa melakukan ini."

  defp time(at), do: at |> LocalTime.to_local() |> Calendar.strftime("%d %b %Y %H:%M")
end
