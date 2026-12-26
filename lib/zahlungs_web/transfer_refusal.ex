defmodule ZahlungsWeb.TransferRefusal do
  @moduledoc """
  What a cashier is told when a transfer's account is refused, given the
  accounts read again afterwards. A lone account left is chosen by itself on
  the screens, so the message names it instead of asking to pick another.
  """

  alias Zahlungs.TransferAccounts

  @reasons [:transfer_account_off, :transfer_account_required, :transfer_account_changed]

  @doc "The refusals this module words."
  def reasons, do: @reasons

  def message(:transfer_account_off, [account]),
    do:
      "Rekening tujuan tadi tidak aktif. Transfer sekarang ke " <>
        TransferAccounts.label(account) <> ". Periksa lagi sebelum bayar."

  def message(:transfer_account_off, _accounts),
    do: "Rekening tujuan ini tidak aktif. Pilih yang lain."

  def message(:transfer_account_changed, _accounts),
    do: "Rekening tujuan baru saja diubah. Periksa lagi sebelum bayar."

  def message(:transfer_account_required, _accounts), do: "Pilih rekening tujuan transfer."
end
