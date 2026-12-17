defmodule ZahlungsWeb.DailyZLiveTest do
  @moduledoc "The daily Z page of a store (`/reports/daily-z`), admins only."
  use ZahlungsWeb.ConnCase, async: true

  import Zahlungs.AccountsFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{LocalTime, Shifts}
  alias ZahlungsWeb.ReportLive.DailyZ

  import ZahlungsWeb.CoreComponents, only: [format_money: 1]

  setup do
    {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
    %{admin: admin}
  end

  defp today, do: LocalTime.today(default_store())

  test "lists the day's shifts and their totals", %{admin: admin} do
    {:ok, closed} = Shifts.close_shift(shift_fixture(user_fixture(name: "Budi")), "0")
    open = shift_fixture(user_fixture(name: "Sari"))

    socket = mount_live(DailyZ, admin)
    page = html(socket)

    assert page =~ "##{closed.id}"
    assert page =~ "##{open.id}"
    assert page =~ "Budi"
    assert page =~ "Sari"
    assert page =~ "masih buka"
    assert page =~ "sementara"
    assert page =~ format_money(socket.assigns.report.totals.net)
  end

  test "the date comes from the params", %{admin: admin} do
    shift = shift_fixture(user_fixture(name: "Budi"))

    assert mount_live(DailyZ, admin, params: %{"date" => "2020-01-01"}) |> html() =~
             "Belum ada shift pada tanggal ini."

    assert mount_live(DailyZ, admin, params: %{"date" => "abc"}) |> html() =~ "##{shift.id}"
  end

  test "the print link carries the date", %{admin: admin} do
    shift_fixture(user_fixture())
    iso = Date.to_iso8601(today())
    page = mount_live(DailyZ, admin, params: %{"date" => iso}) |> html()
    assert page =~ "/reports/daily-z/print?date=#{iso}"
  end

  test "no print button on a day without shifts", %{admin: admin} do
    page = mount_live(DailyZ, admin, params: %{"date" => "2020-01-01"}) |> html()
    refute page =~ "/reports/daily-z/print"
  end

  test "picking a date patches the page", %{admin: admin} do
    socket = mount_live(DailyZ, admin) |> event("set_date", %{"date" => "2020-01-01"})
    assert live_redirect(socket) == "/reports/daily-z?date=2020-01-01"
  end

  test "all stores asks for one store", %{admin: admin} do
    page = mount_live(DailyZ, admin, store: "all") |> html()
    assert page =~ "Pilih satu toko di atas untuk melihat rekap harian."
  end

  test "a cashier is refused", %{conn: conn} do
    conn = conn |> log_in_user(user_fixture()) |> get("/reports/daily-z")
    assert redirected_to(conn) != "/reports/daily-z"
  end

  test "admins reach it from the menu", %{conn: conn, admin: admin} do
    html = conn |> log_in_user(admin) |> get("/home") |> html_response(200)
    assert html =~ "/reports/daily-z"
    assert html =~ "Rekap harian"
  end
end
