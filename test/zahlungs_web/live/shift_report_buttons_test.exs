defmodule ZahlungsWeb.ShiftReportButtonsTest do
  @moduledoc "The buttons that open a shift's X/Z report."
  use ZahlungsWeb.ConnCase, async: true

  import Zahlungs.ShiftsFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.Shifts
  alias ZahlungsWeb.{CashierLive, ShiftLive}

  test "the cashier's close popup prints X, and a closed shift's Z" do
    cashier = user_on_shift_fixture()
    shift = Shifts.current_shift(cashier)

    socket = CashierLive |> mount_live(cashier) |> event("toggle_close")
    html = html(socket)
    assert html =~ "Cetak laporan sementara"
    assert html =~ "/shifts/#{shift.id}/print"

    html =
      socket
      |> event("close_shift", %{"counted_cash" => "0", "note" => ""})
      |> html()

    assert html =~ "Cetak laporan tutup shift"
    assert html =~ "/shifts/#{shift.id}/print"
  end

  test "the shift detail prints X while open, Z once closed" do
    cashier = user_on_shift_fixture()
    shift = Shifts.current_shift(cashier)

    show = fn ->
      mount_live(ShiftLive.Index, cashier, action: :show, params: %{"id" => "#{shift.id}"})
    end

    html = html(show.())
    assert html =~ "Cetak laporan sementara"
    assert html =~ "/shifts/#{shift.id}/print"

    {:ok, _} = Shifts.close_shift(shift, "0")
    assert html(show.()) =~ "Cetak laporan tutup shift"
  end
end
