defmodule ZahlungsWeb.BaristaLiveTest do
  use ZahlungsWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]
  import Zahlungs.AccountsFixtures
  import Zahlungs.CatalogFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Accounts, Barista, Repo, Sales}
  alias ZahlungsWeb.BaristaLive

  setup do
    store = coffee_store_fixture(%{name: "Kedai Contoh"})
    cashier = user_on_shift_fixture(%{store_id: store.id})
    %{store: store, cashier: cashier, kopi: menu_fixture(%{name: "Es Kopi Susu"})}
  end

  defp admin(attrs \\ %{}) do
    {:ok, admin} = Accounts.set_user_role(user_fixture(attrs), "admin")
    admin
  end

  defp sell(ctx, line \\ %{}) do
    cart = [Map.merge(%{product_id: ctx.kopi.id, quantity: 1}, line)]
    {:ok, sale} = Sales.create_sale(ctx.cashier, cart, %{amount_paid: "100000"})
    sale
  end

  defp open(ctx, opts \\ []),
    do: mount_live(BaristaLive, ctx.cashier, [connected: true] ++ opts)

  defp paid_ago(sale, seconds) do
    at = NaiveDateTime.add(NaiveDateTime.utc_now(:second), -seconds)
    orders = from o in "barista_orders", where: o.sale_id == ^sale.id
    Repo.update_all(orders, set: [inserted_at: at])
    sale
  end

  defp press(socket, name, sale),
    do: event(socket, name, %{"id" => "#{sale.barista_order.id}"})

  # Later than a double tap would come.
  defp pause(socket) do
    Process.sleep(450)
    socket
  end

  defp changed(socket, ctx), do: info(socket, {:barista_changed, ctx.store.id})

  # The cards to make, then those finished last: `[number]`.
  defp queue(socket) do
    [waiting, done] = socket |> html() |> String.split(~s(id="barista-done"))
    {cards(waiting), cards(done)}
  end

  defp cards(html) do
    for [_, number] <- Regex.scan(~r{Antrean </span>\s*(\d+)}, html),
        do: String.to_integer(number)
  end

  describe "who may open it" do
    test "a cashier and an admin of a coffee store", ctx do
      for user <- [ctx.cashier, admin(%{store_id: ctx.store.id})] do
        html = ctx.conn |> log_in_user(user) |> get("/barista") |> html_response(200)
        assert html =~ "Layar barista"
        assert html =~ "Belum ada pesanan."
      end
    end

    test "not a guest, nor the platform operator", ctx do
      assert redirected_to(get(ctx.conn, "/barista")) == "/users/log_in"
      conn = ctx.conn |> log_in_user(superadmin_fixture()) |> get("/barista")
      assert redirected_to(conn) == "/platform/organizations"
    end

    test "on all stores or in a retail store there is a sentence instead", ctx do
      sale = sell(ctx)
      retail = user_fixture()

      for {user, store, sentence} <- [
            {admin(), "all", "Pilih satu toko dulu"},
            {retail, nil, "khusus cabang kedai kopi"}
          ] do
        socket = mount_live(BaristaLive, user, connected: true, store: store)

        for socket <- [socket, press(socket, "finish", sale), info(socket, :tick)] do
          assert html(socket) =~ sentence
          refute html(socket) =~ "Selesai"
        end
      end

      assert Repo.reload!(sale.barista_order).status == "waiting"
    end
  end

  describe "the cards" do
    test "say what to make, for whom and since when", ctx do
      size = option_group_fixture(name: "Ukuran", products: [ctx.kopi])

      sale =
        sell(ctx, %{quantity: 2, option_ids: [option_id(size, "Besar")], note: "es <b>sedikit"})

      sales = from s in "sales", where: s.id == ^sale.id
      Repo.update_all(sales, set: [table_number: 3, order_name: "Sari <b>"])
      paid_ago(sale, 6 * 60 + 10)
      html = ctx |> open() |> html()

      for text <- [
            "Meja 3 · Sari &lt;b&gt;",
            "6 menit",
            "2×",
            "Es Kopi Susu",
            "Besar",
            "Catatan: es &lt;b&gt;sedikit",
            "Selesai"
          ],
          do: assert(html =~ text)

      refute html =~ "Belum ada pesanan."
      refute html =~ "Dibatalkan"
    end

    test "the wait in words", ctx do
      for {seconds, words} <- [{20, "baru saja"}, {60, "1 menit"}, {3700, "1 jam 1 menit"}] do
        sale = ctx |> sell() |> paid_ago(seconds)
        socket = open(ctx)
        assert html(socket) =~ words
        press(socket, "finish", sale)
        Repo.delete_all(from o in "barista_orders", where: o.sale_id == ^sale.id)
      end
    end

    test "are finished with one tap and can be put back", ctx do
      [first, _second] = [sell(ctx), sell(ctx)]
      socket = open(ctx)
      assert queue(socket) == {[1, 2], []}

      socket = press(socket, "finish", first)
      assert queue(socket) == {[2], [1]}
      assert html(socket) =~ "Kembalikan"

      socket = socket |> pause() |> press("undo", first)
      assert queue(socket) == {[1, 2], []}
    end

    test "a double tap doesn't finish the card that moved into its place", ctx do
      [first, second] = [sell(ctx), sell(ctx)]
      socket = ctx |> open() |> press("finish", first) |> press("finish", second)
      assert queue(socket) == {[2], [1]}
      assert socket |> pause() |> press("finish", second) |> queue() == {[], [2, 1]}
    end

    test "a tap just after another tablet moved the cards does nothing", ctx do
      [first, second, third] = for _ <- 1..3, do: sell(ctx)
      socket = open(ctx)

      :ok = Barista.finish(scope(ctx.cashier), first.barista_order.id)
      socket = socket |> changed(ctx) |> press("finish", third)
      assert queue(socket) == {[2, 3], [1]}

      :ok = Barista.finish(scope(ctx.cashier), second.barista_order.id)
      socket = socket |> pause() |> changed(ctx) |> press("undo", first)
      assert queue(socket) == {[3], [2, 1]}
      assert socket |> pause() |> press("undo", first) |> queue() == {[1, 3], [2]}
    end

    test "a new order at the end moves nothing: a tap counts at once", ctx do
      first = sell(ctx)
      socket = open(ctx)
      sell(ctx)
      assert socket |> changed(ctx) |> press("finish", first) |> queue() == {[2], [1]}
    end

    test "tell the sound button what is there and what is still to be made", ctx do
      [done, gone, waiting] = for _ <- 1..3, do: sell(ctx)
      :ok = Barista.finish(scope(ctx.cashier), done.barista_order.id)
      {:ok, _} = Sales.void_sale(gone, ctx.cashier, "salah input")
      html = ctx |> open() |> html()

      for sale <- [done, gone, waiting],
          do: assert(html =~ ~s(data-order="#{sale.barista_order.id}"))

      assert [[_, id]] = Regex.scan(~r{<li[^>]*data-order="(\d+)"[^>]*data-to-make}, html)
      assert id == "#{waiting.barista_order.id}"
    end

    test "of a sale taken back say so, and are put away", ctx do
      sale = sell(ctx)
      socket = open(ctx)
      {:ok, _} = Sales.void_sale(sale, ctx.cashier, "salah input")

      socket = changed(socket, ctx)
      assert html(socket) =~ "Dibatalkan"
      assert html(socket) =~ "Tutup"
      refute html(socket) =~ "Selesai"
      assert socket.assigns.page_title == "Layar barista"
      assert socket |> press("finish", sale) |> queue() == {[], []}
    end
  end

  describe "while it is open" do
    test "a new order beeps; what was there, finished or put back doesn't", ctx do
      first = sell(ctx)
      socket = open(ctx)
      assert pushed_events(socket) == []

      second = sell(ctx)
      assert_received {:barista_changed, _}
      socket = changed(socket, ctx)
      assert pushed_events(socket) == [{"beep", %{type: "ok"}}]
      assert queue(socket) == {[1, 2], []}

      # Another tablet finishes one, and puts it back.
      :ok = Barista.finish(scope(ctx.cashier), first.barista_order.id)
      socket = changed(socket, ctx)
      assert {queue(socket), pushed_events(socket)} == {{[2], [1]}, []}
      :ok = Barista.undo(scope(ctx.cashier), first.barista_order.id)
      socket = changed(socket, ctx)
      assert {queue(socket), pushed_events(socket)} == {{[1, 2], []}, []}

      {:ok, _} = Sales.void_sale(second, ctx.cashier, "salah input")
      assert socket |> changed(ctx) |> pushed_events() == []
    end

    test "a new order beeps once, whatever shows it first", ctx do
      first = sell(ctx)
      beep = [{"beep", %{type: "ok"}}]

      # The page looked by itself, or for a tap, before it heard of the order.
      socket = open(ctx)
      sell(ctx)
      socket = info(socket, :tick)
      assert pushed_events(socket) == beep
      assert socket |> changed(ctx) |> pushed_events() == []

      socket = open(ctx)
      sell(ctx)
      socket = press(socket, "finish", first)
      assert pushed_events(socket) == beep
      assert socket |> changed(ctx) |> pushed_events() == []
    end

    test "the title counts what is to be made", ctx do
      assert open(ctx).assigns.page_title == "Layar barista"
      [first, _] = [sell(ctx), sell(ctx)]
      socket = open(ctx)
      assert socket.assigns.page_title == "(2) Layar barista"
      assert press(socket, "finish", first).assigns.page_title == "(1) Layar barista"
    end

    test "minutes go on, and an order of 12 hours ago leaves", ctx do
      sale = sell(ctx)
      socket = open(ctx)
      assert html(socket) =~ "baru saja"

      paid_ago(sale, 5 * 60)
      socket = info(socket, :tick)
      assert html(socket) =~ "5 menit"
      assert pushed_events(socket) == []

      paid_ago(sale, 12 * 60 * 60 + 5)
      assert socket |> info(:tick) |> queue() == {[], []}
    end
  end
end
