defmodule ZahlungsWeb.DailyZReportControllerTest do
  @moduledoc "The daily Z report of a store (`/reports/daily-z/print`), 58 mm paper."
  use ZahlungsWeb.ConnCase, async: true

  import Zahlungs.AccountsFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{LocalTime, Shifts}

  setup %{conn: conn} do
    {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
    %{admin: admin, conn: log_in_user(conn, admin)}
  end

  defp today, do: Calendar.strftime(LocalTime.today(default_store()), "%d/%m/%Y")

  test "prints the day's Z once every shift is closed", %{conn: conn} do
    cashier = user_fixture(name: "Budi")
    {:ok, shift} = Shifts.close_shift(shift_fixture(cashier), "0")

    html = conn |> get("/reports/daily-z/print") |> html_response(200)

    assert html =~ "LAPORAN Z HARIAN"
    refute html =~ "(sementara)"
    assert html =~ "58mm"
    assert html =~ "Total selisih"
    assert html =~ "Disusun"
    assert html =~ "Pemilik/Supervisor"
    assert html =~ "##{shift.id} Budi"
    assert html =~ today()
  end

  test "provisional while a shift is open", %{conn: conn} do
    shift = shift_fixture(user_fixture(name: "Sari"))

    html = conn |> get("/reports/daily-z/print") |> html_response(200)

    assert html =~ "LAPORAN Z HARIAN (sementara)"
    assert html =~ "Bukan laporan akhir"
    assert html =~ "Belum tutup: ##{shift.id} Sari"
    assert html =~ "masih buka"
    refute html =~ "Total selisih"
  end

  test "a bad date falls back to today", %{conn: conn} do
    for date <- ["abc", "2026-13-40", ""] do
      html = conn |> get("/reports/daily-z/print?date=#{date}") |> html_response(200)
      assert html =~ today()
    end
  end

  test "a given date", %{conn: conn} do
    html = conn |> get("/reports/daily-z/print?date=2020-01-01") |> html_response(200)
    assert html =~ "01/01/2020"
    assert html =~ "Belum ada shift pada tanggal ini."
  end

  test "a cashier is refused", %{conn: conn} do
    conn = conn |> log_in_user(user_fixture()) |> get("/reports/daily-z/print")
    assert redirected_to(conn) != "/reports/daily-z/print"
  end

  test "all stores is sent back to the page", %{conn: conn} do
    conn = post(conn, "/stores/select", %{"store_id" => "all"})
    conn = conn |> recycle() |> get("/reports/daily-z/print?date=2020-01-01")

    assert redirected_to(conn) == "/reports/daily-z?date=2020-01-01"

    assert Phoenix.Flash.get(conn.assigns.flash, :error) ==
             "Pilih satu toko di atas untuk melihat laporan Z harian."
  end
end
