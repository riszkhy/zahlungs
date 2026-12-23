defmodule ZahlungsWeb.WalletLevel do
  @moduledoc """
  How a low prepaid balance (`Zahlungs.ServiceWallets.level/2`) is told: the
  same words on an admin's pages and the platform operator's.
  """
  use Phoenix.Component

  import ZahlungsWeb.CoreComponents, only: [format_price: 1]
  import ZahlungsWeb.MdComponents, only: [md_badge: 1]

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
end
