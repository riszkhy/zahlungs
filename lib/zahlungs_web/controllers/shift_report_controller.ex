defmodule ZahlungsWeb.ShiftReportController do
  @moduledoc """
  The X/Z report of a shift (`/shifts/:id/print`) on 58 mm paper: X while the
  shift is open, Z once it is closed. Its cashier or an admin only.
  """
  use ZahlungsWeb, :controller

  alias Zahlungs.Shifts

  def show(conn, %{"id" => id}) do
    shift = Shifts.get_shift!(conn.assigns.current_scope, id)
    user = conn.assigns.current_user

    if shift.user_id == user.id or user.role == "admin" do
      conn
      |> put_root_layout(html: false)
      |> put_layout(html: false)
      |> render(:show,
        shift: shift,
        report: Shifts.shift_report(shift),
        printed_at: Zahlungs.LocalTime.now(shift.store)
      )
    else
      conn |> put_status(404) |> text("Not found")
    end
  end
end
