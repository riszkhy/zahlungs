defmodule ZahlungsWeb.WalletLevel do
  @moduledoc """
  How a low prepaid balance (`Zahlungs.ServiceWallets.level/2`) is told, and
  its limit changed: the same words on an admin's pages and the platform
  operator's.
  """
  use Phoenix.Component

  import ZahlungsWeb.CoreComponents, only: [format_price: 1]
  import ZahlungsWeb.MdComponents

  alias Phoenix.LiveView.JS

  attr :level, :atom, required: true

  @doc "\"Menipis\" or \"Habis\"; nothing for a balance that is enough."
  def badge(assigns) do
    ~H"""
    <.md_badge :if={@level == :low} tone="warning">Menipis</.md_badge>
    <.md_badge :if={@level == :empty} tone="error">Habis</.md_badge>
    """
  end

  @doc "What the organization's admin reads."
  def text(:low, balance), do: "Saldo layanan menipis: #{format_price(balance)}"
  def text(:empty, balance), do: "Saldo layanan habis: #{format_price(balance)}"

  @doc "From which balance on the page's reader is warned."
  def limit_text(limit) do
    if Decimal.positive?(limit),
      do: "Ingatkan bila di bawah #{format_price(limit)}",
      else: "Ingatkan bila saldo habis"
  end

  attr :limiting, :map, required: true, doc: "`value` as typed, and its `error` or nil"

  @doc """
  The popup that changes the limit. The page handles `save_limit` (`"limit"`)
  and `close_limit`.
  """
  def limit_dialog(assigns) do
    ~H"""
    <.md_dialog
      id="limit-dialog"
      show
      on_cancel={JS.push("close_limit")}
    >
      <:title>Batas pengingat saldo</:title>
      <form id="limit-form" phx-submit="save_limit" class="mt-4">
        <.md_text_field
          id="limit-amount"
          name="limit"
          value={@limiting.value}
          label="Ingatkan bila di bawah (Rp)"
          supporting="Isi 0 bila hanya perlu diingatkan saat saldo habis. Penjualan tidak ditolak karena batas ini."
          inputmode="numeric"
          autocomplete="off"
          phx-hook="MoneyInput"
          data-strict
          errors={List.wrap(@limiting.error)}
        />
      </form>
      <:actions>
        <.md_button variant="text" type="button" phx-click="close_limit">Batal</.md_button>
        <.md_button type="submit" form="limit-form" phx-disable-with="Menyimpan...">Simpan</.md_button>
      </:actions>
    </.md_dialog>
    """
  end
end
