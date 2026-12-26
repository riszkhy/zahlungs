defmodule ZahlungsWeb.ShiftReportHTML do
  use ZahlungsWeb, :html

  embed_templates "shift_report_html/*"

  @doc "The 58 mm stylesheet shared by the shift slip and the daily Z slip."
  def slip_style(assigns)

  @doc "The figures of a slip, Penjualan to the cash-out lines: a shift's report or a day's totals."
  attr :report, :map, required: true
  def figures(assigns)

  @cash_out_labels %{
    "cash_drop" => "Setor brankas",
    "expense" => "Pengeluaran",
    "consignment_payment" => "Bayar konsinyasi",
    "refund" => "Refund",
    "deposit_topup" => "Top-up deposit",
    "customer_refund" => "Kembalian lebih bayar"
  }

  def cash_out_label(category), do: Map.get(@cash_out_labels, category, category)

  def local(nil, _store), do: "—"

  def local(datetime, store),
    do: Calendar.strftime(Zahlungs.LocalTime.to_local(datetime, store), "%d/%m/%Y %H:%M")

  @doc "The variance as the drawer saw it: \"+1.000 lebih\" / \"-1.000 kurang\" / \"0 pas\"."
  def variance_text(nil), do: "—"

  def variance_text(variance) do
    cond do
      Decimal.gt?(variance, 0) -> "#{format_money(variance)} lebih"
      Decimal.lt?(variance, 0) -> "#{format_money(Decimal.abs(variance))} kurang"
      true -> "pas"
    end
  end
end
