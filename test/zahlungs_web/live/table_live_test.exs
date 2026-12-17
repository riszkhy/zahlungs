defmodule ZahlungsWeb.TableLiveTest do
  @moduledoc "The tables of a coffee store (`/admin/stores/:id/tables`) and their print page."
  # Not async: writing tables takes gap locks on dining_tables that the
  # sandbox holds until the test ends, which stalls a parallel table test.
  use ZahlungsWeb.ConnCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.StoresFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.Tables
  alias ZahlungsWeb.TableLive

  defp admin_fixture do
    {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
    admin
  end

  defp svgs(html), do: length(Regex.scan(~r/aria-label="QR pesan Meja/, html))

  test "admins only, for both the page and the print page", %{conn: conn} do
    store = coffee_store_fixture()

    for path <- ["/admin/stores/#{store.id}/tables", "/admin/stores/#{store.id}/tables/print"] do
      assert conn |> log_in_user(user_fixture()) |> get(path) |> redirected_to() == "/"
    end
  end

  test "the admin sets the count and sees one QR per table" do
    store = coffee_store_fixture(%{name: "Kedai Contoh"})

    socket =
      TableLive.Index
      |> mount_live(admin_fixture(), params: %{"id" => "#{store.id}"})
      |> event("save_count", %{"count" => "4"})

    assert flash(socket, :info) == "4 meja aktif."
    html = html(socket)
    for n <- 1..4, do: assert(html =~ "Meja #{n}")
    assert svgs(html) == 4
    assert html =~ ~s(aria-label="QR pesan Meja 4")

    socket = event(socket, "save_count", %{"count" => "500"})
    assert socket.assigns.count_error == "Jumlah meja harus 0 sampai 200."
    assert html(socket) =~ "Jumlah meja harus 0 sampai 200."
    assert length(Tables.list(store)) == 4
  end

  test "lowering the count asks first, naming the tables that stop working" do
    store = coffee_store_fixture()
    admin = admin_fixture()
    {:ok, _} = Tables.set_count(admin, store, 12)

    socket =
      TableLive.Index
      |> mount_live(admin, params: %{"id" => "#{store.id}"})
      |> event("save_count", %{"count" => "8"})

    assert html(socket) =~ "Meja 9–12 akan dinonaktifkan"
    assert length(Tables.list(store)) == 12

    assert socket |> event("cancel_lower") |> Map.get(:assigns) |> Map.get(:lowering) == nil

    socket = event(socket, "confirm_lower")
    assert flash(socket, :info) == "8 meja aktif."
    assert length(Tables.list(store)) == 8
  end

  test "with no tables yet the page says how to start" do
    html =
      TableLive.Index
      |> mount_live(admin_fixture(), params: %{"id" => "#{coffee_store_fixture().id}"})
      |> html()

    assert html =~ "Belum ada meja."
  end

  test "Ganti QR gives that table a new token" do
    store = coffee_store_fixture()
    admin = admin_fixture()
    {:ok, _} = Tables.set_count(admin, store, 2)
    [one, _] = Tables.list(store)

    socket =
      TableLive.Index
      |> mount_live(admin, params: %{"id" => "#{store.id}"})
      |> event("ask_regenerate", %{"id" => one.id})

    assert html(socket) =~ "Ganti QR meja 1?"
    assert hd(Tables.list(store)).token == one.token

    socket = event(socket, "confirm_regenerate")
    assert flash(socket, :info) == "QR meja 1 diganti. Cetak dan tempel QR yang baru."
    assert hd(Tables.list(store)).token != one.token
  end

  test "a retail store has no tables form" do
    store = store_fixture(%{business_type: "retail"})

    html =
      TableLive.Index
      |> mount_live(admin_fixture(), params: %{"id" => "#{store.id}"})
      |> html()

    assert html =~ "Halaman meja hanya untuk cabang Kedai kopi."
    refute html =~ ~s(phx-submit="save_count")
  end

  test "another organization's store is not found" do
    admin = admin_fixture()
    theirs = in_org(organization_fixture(), fn -> store_fixture(%{business_type: "coffee"}) end)

    assert_raise Ecto.NoResultsError, fn ->
      mount_live(TableLive.Index, admin, params: %{"id" => "#{theirs.id}"})
    end
  end

  test "the print page has the store's name and one QR per table", %{conn: conn} do
    store = coffee_store_fixture(%{name: "Kedai Contoh"})
    admin = admin_fixture()
    {:ok, _} = Tables.set_count(admin, store, 3)

    html =
      conn
      |> log_in_user(admin)
      |> get("/admin/stores/#{store.id}/tables/print")
      |> html_response(200)

    assert html =~ "Kedai Contoh"
    assert html =~ "Meja 3"
    assert svgs(html) == 3
    assert html =~ "@page"

    one =
      conn
      |> log_in_user(admin)
      |> get("/admin/stores/#{store.id}/tables/print?meja=2")
      |> html_response(200)

    assert svgs(one) == 1
    assert one =~ "Meja 2"
  end

  test "Unduh PDF downloads the tables' QR codes, or one table's", %{conn: conn} do
    store = coffee_store_fixture(%{name: "Kedai Contoh"})
    admin = admin_fixture()
    {:ok, _} = Tables.set_count(admin, store, 3)

    conn = conn |> log_in_user(admin) |> get("/admin/stores/#{store.id}/tables/pdf")

    assert conn.status == 200
    assert hd(get_resp_header(conn, "content-type")) =~ "application/pdf"

    assert hd(get_resp_header(conn, "content-disposition")) =~
             ~s(attachment; filename="qr-meja-kedai-contoh.pdf")

    assert conn.resp_body =~ "%PDF-1.4"
    assert conn.resp_body =~ "(Meja 3)"

    one =
      build_conn()
      |> log_in_user(admin)
      |> get("/admin/stores/#{store.id}/tables/pdf?meja=2")

    assert one.resp_body =~ "(Meja 2)"
    refute one.resp_body =~ "(Meja 3)"
    assert hd(get_resp_header(one, "content-disposition")) =~ "qr-meja-kedai-contoh-2.pdf"

    assert build_conn()
           |> log_in_user(user_fixture())
           |> get("/admin/stores/#{store.id}/tables/pdf")
           |> redirected_to() == "/"
  end

  test "the tables page and the print page offer the PDF", %{conn: conn} do
    store = coffee_store_fixture()
    admin = admin_fixture()
    {:ok, _} = Tables.set_count(admin, store, 1)

    html = TableLive.Index |> mount_live(admin, params: %{"id" => "#{store.id}"}) |> html()
    assert html =~ "Unduh PDF"
    assert html =~ "/admin/stores/#{store.id}/tables/pdf"

    print =
      conn
      |> log_in_user(admin)
      |> get("/admin/stores/#{store.id}/tables/print")
      |> html_response(200)

    assert print =~ "/admin/stores/#{store.id}/tables/pdf"
  end

  test "the print page of a store without tables says so", %{conn: conn} do
    store = coffee_store_fixture()

    html =
      conn
      |> log_in_user(admin_fixture())
      |> get("/admin/stores/#{store.id}/tables/print")
      |> html_response(200)

    assert html =~ "Belum ada meja untuk dicetak."
  end
end
