defmodule ZahlungsWeb.DailyZReportController do
  @moduledoc """
  The daily Z report of one store (`/reports/daily-z/print?date=…`) on 58 mm
  paper: every shift opened that local day, summed (`Shifts.daily_report/2`).
  Admins only (router); the store is the navbar's choice, never a param.
  """
  use ZahlungsWeb, :controller

  alias Zahlungs.{LocalTime, Shifts}

  @no_store "Pilih satu toko di atas untuk melihat laporan Z harian."

  def show(conn, params) do
    scope = conn.assigns.current_scope
    date = LocalTime.parse_date(params["date"], scope.store)

    case Shifts.daily_report(scope, date) do
      {:ok, report} ->
        conn
        |> put_root_layout(html: false)
        |> put_layout(html: false)
        |> render(:show, report: report, printed_at: LocalTime.now(report.store))

      {:error, :no_store} ->
        conn
        |> put_flash(:error, @no_store)
        |> redirect(to: "/reports/daily-z?" <> URI.encode_query(date: Date.to_iso8601(date)))
    end
  end
end
