defmodule ZahlungsWeb.ShiftReportControllerTest do
  @moduledoc "The X/Z report of a shift (`/shifts/:id/print`), 58 mm paper."
  use ZahlungsWeb.ConnCase, async: true

  import Zahlungs.AccountsFixtures
  import Zahlungs.CatalogFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{Sales, Shifts}

  setup do
    cashier = user_on_shift_fixture()
    %{cashier: cashier, shift: Shifts.current_shift(cashier)}
  end

  defp print(conn, user, shift),
    do: conn |> log_in_user(user) |> get("/shifts/#{shift.id}/print")

  defp sell(user, payment) do
    product = product_fixture(price: Decimal.new("10000"), stock: 5)
    {:ok, sale} = Sales.create_sale(user, [%{product_id: product.id, quantity: 1}], payment)
    sale
  end

  test "an open shift prints an X report", %{conn: conn} = ctx do
    html = conn |> print(ctx.cashier, ctx.shift) |> html_response(200)

    assert html =~ "LAPORAN SEMENTARA (shift masih buka)"
    assert html =~ "Bukan laporan akhir"
    assert html =~ "58mm"
    refute html =~ "Kas dihitung"
  end

  test "a closed shift prints a Z report with the counted cash", %{conn: conn} = ctx do
    sell(ctx.cashier, %{amount_paid: "10000"})
    {:ok, closed} = Shifts.close_shift(ctx.shift, "9000")

    html = conn |> print(ctx.cashier, closed) |> html_response(200)

    assert html =~ "LAPORAN TUTUP SHIFT"
    assert html =~ "Kas dihitung"
    assert html =~ "kurang"
    refute html =~ "Bukan laporan akhir"
  end

  test "the sections: store, methods, transfer account, cash out, signatures",
       %{conn: conn} = ctx do
    account = transfer_account_fixture(%{account_number: "1234567890"})
    sell(ctx.cashier, %{payment_method: "qris", amount_paid: "10000"})

    sell(ctx.cashier, %{
      payment_method: "transfer",
      amount_paid: "10000",
      transfer_account_id: account.id
    })

    {:ok, _} =
      Shifts.add_cash_movement(ctx.shift, %{"category" => "cash_drop", "amount" => "1000"})

    html = conn |> print(ctx.cashier, ctx.shift) |> html_response(200)

    assert html =~ ctx.shift |> Zahlungs.Repo.preload(:store) |> then(& &1.store.name)
    assert html =~ "QRIS"
    assert html =~ "Bank Contoh 1234567890"
    assert html =~ "Setor brankas"
    assert html =~ "Kasir"
    assert html =~ "Supervisor"
  end

  test "a return after the shift closed is marked", %{conn: conn} = ctx do
    {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
    shift_fixture(admin)
    sale = sell(ctx.cashier, %{amount_paid: "10000"})
    {:ok, closed} = Shifts.close_shift(ctx.shift, "10000")
    {:ok, _} = Sales.return_sale(sale, admin)

    html = conn |> print(ctx.cashier, closed) |> html_response(200)
    assert html =~ "sesudah tutup"
  end

  test "a void after the shift closed is marked", %{conn: conn} = ctx do
    {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
    shift_fixture(admin)
    sale = sell(ctx.cashier, %{amount_paid: "10000"})
    {:ok, closed} = Shifts.close_shift(ctx.shift, "10000")
    {:ok, _} = Sales.void_sale(sale, admin, "salah input")

    html = conn |> print(ctx.cashier, closed) |> html_response(200)
    assert html =~ ~r/Void \(1x\).*?1x sesudah tutup shift/s
  end

  test "transfer accounts have their own heading", %{conn: conn} = ctx do
    account = transfer_account_fixture(%{account_number: "1234567890"})

    sell(ctx.cashier, %{
      payment_method: "transfer",
      amount_paid: "10000",
      transfer_account_id: account.id
    })

    html = conn |> print(ctx.cashier, ctx.shift) |> html_response(200)
    assert html =~ ~r/Transfer per rekening.*Bank Contoh 1234567890/s
  end

  test "only the shift's cashier or an admin", %{conn: conn} = ctx do
    assert conn |> get("/shifts/#{ctx.shift.id}/print") |> redirected_to() == "/users/log_in"

    assert build_conn()
           |> print(user_fixture(), ctx.shift)
           |> response(404)

    {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
    assert build_conn() |> print(admin, ctx.shift) |> html_response(200) =~ "LAPORAN SEMENTARA"
  end
end
