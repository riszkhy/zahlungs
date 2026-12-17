defmodule ZahlungsWeb.DailyZReportHTML do
  use ZahlungsWeb, :html

  import ZahlungsWeb.ShiftReportHTML, only: [figures: 1, slip_style: 1, variance_text: 1]

  embed_templates "daily_z_report_html/*"

  @doc "A shift's cashier as printed: their name, else their email."
  def cashier(%{user: %{name: name}}) when is_binary(name) and name != "", do: name
  def cashier(%{user: %{email: email}}), do: email
  def cashier(_shift), do: "—"

  @doc "Local `HH:MM` of a stored time, or \"—\"."
  def hm(nil, _store), do: "—"

  def hm(datetime, store),
    do: Calendar.strftime(Zahlungs.LocalTime.to_local(datetime, store), "%H:%M")
end
