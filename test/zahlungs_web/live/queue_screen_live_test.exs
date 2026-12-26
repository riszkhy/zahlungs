defmodule ZahlungsWeb.QueueScreenLiveTest do
  @moduledoc "The customers' queue page (`/q/:token`), opened without a login."
  use ZahlungsWeb.ConnCase, async: true

  import Ecto.Query, only: [from: 2]
  import Zahlungs.AccountsFixtures
  import Zahlungs.CatalogFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Accounts, Barista, QueueScreen, Repo, Sales, Stores}
  alias ZahlungsWeb.QueueScreenLive

  @dead "Link layar ini tidak berlaku. Minta link baru ke admin kedai."

  setup do
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    store = coffee_store_fixture(%{name: "Kedai Contoh"})
    {:ok, store} = QueueScreen.new_link(admin, store.id)
    cashier = user_on_shift_fixture(%{store_id: store.id})
    kopi = menu_fixture(%{name: "Es Kopi Susu"})
    %{admin: admin, store: store, cashier: cashier, kopi: kopi, token: store.screen_token}
  end

  defp sell(ctx) do
    cart = [%{product_id: ctx.kopi.id, quantity: 1}]
    {:ok, sale} = Sales.create_sale(ctx.cashier, cart, %{amount_paid: "100000"})
    sale
  end

  defp finish(ctx, sale), do: Barista.finish(scope(ctx.cashier), sale.barista_order.id)
  defp undo(ctx, sale), do: Barista.undo(scope(ctx.cashier), sale.barista_order.id)

  defp set(sales, changes) do
    ids = Enum.map(List.wrap(sales), & &1.id)
    Repo.update_all(from(o in "barista_orders", where: o.sale_id in ^ids), set: changes)
  end

  defp ago(seconds), do: NaiveDateTime.add(NaiveDateTime.utc_now(:second), -seconds)

  # As a customer's browser: whoever is signed in there plays no part.
  defp open(token),
    do: mount_live(QueueScreenLive, nil, connected: true, params: %{"token" => token})

  defp changed(socket, ctx), do: info(socket, {:barista_changed, ctx.store.id})

  # Runs `fun` with a database that doesn't answer, as after a restart of the server.
  defp without_database(fun) do
    away = [
      hostname: "127.0.0.1",
      port: 1,
      pool: DBConnection.ConnectionPool,
      pool_size: 1,
      queue_target: 50,
      queue_interval: 100
    ]

    id = System.unique_integer()
    repo = start_supervised!(Supervisor.child_spec({Repo, [name: nil] ++ away}, id: id))
    previous = Repo.put_dynamic_repo(repo)

    try do
      fun.()
    after
      Repo.put_dynamic_repo(previous)
      stop_supervised!(id)
    end
  end

  defp away?(socket), do: html(socket) =~ ~s(id="queue-waiting")

  # `{ready, making}`, each `[number]`, as the page shows them.
  defp shown(socket) do
    case socket |> html() |> String.split(~s(id="queue-making")) do
      [ready, making] -> {numbers(ready), numbers(making)}
      [_neither] -> :nothing
    end
  end

  defp numbers(html) do
    for [_, number] <- Regex.scan(~r{Antrean </span>\s*(\d+)}, html),
        do: String.to_integer(number)
  end

  describe "opening it" do
    test "needs no login, and a login elsewhere changes nothing", ctx do
      finish(ctx, sell(ctx))
      sell(ctx)
      other = in_org(organization_fixture(), fn -> user_fixture() end)

      for conn <- [
            ctx.conn,
            log_in_user(ctx.conn, other),
            log_in_user(ctx.conn, superadmin_fixture())
          ] do
        html = conn |> get("/q/#{ctx.token}") |> html_response(200)
        assert html =~ "Kedai Contoh"
        assert numbers(html) == [1, 2]
        assert html =~ ~r{<title[^>]*>\s*Antrean · Kedai Contoh\s*</title>}
        assert html =~ ~s(<meta name="robots" content="noindex")

        # The way to nowhere else.
        for [_, href] <- Regex.scan(~r/(?:href|action)="([^"]*)"/, html),
            do: assert(href =~ ~r{^/assets/})

        refute html =~ "Menu"
      end
    end

    test "tells the number and the table, nothing else of an order", ctx do
      sale = sell(ctx)
      sales = from s in "sales", where: s.id == ^sale.id
      Repo.update_all(sales, set: [table_number: 3, order_name: "Sari"])

      for ready? <- [false, true] do
        if ready?, do: finish(ctx, sale)
        html = ctx.conn |> get("/q/#{ctx.token}") |> html_response(200)
        assert html =~ "Meja 3"
        for text <- ["Sari", "Es Kopi Susu"], do: refute(html =~ text)
        # Outside the tags: the page's own random tokens may hold any two letters.
        refute Regex.replace(~r/<[^>]*>/, html, "") =~ "Rp"

        # `data-order` is the day and the number; its shape is tested below.
        attributes =
          Regex.scan(~r/ (?:id|name|data-(?!order|phx-s)[\w-]+|phx-[\w-]+)="([^"]*)"/, html)

        for [_, value] <- attributes,
            id <- [sale.id, sale.barista_order.id],
            do: refute(value =~ ~r/\b#{id}\b/)
      end
    end

    test "a link that isn't one says so", ctx do
      sell(ctx)
      old = ctx.token
      {:ok, _} = QueueScreen.new_link(ctx.admin, ctx.store.id)

      for token <- [old, "abc", "abcdefghjk", "%FF"] do
        html = ctx.conn |> get("/q/#{token}") |> html_response(200)
        assert html =~ @dead
        refute html =~ "Kedai Contoh"
        assert numbers(html) == []
      end
    end
  end

  describe "an open screen" do
    test "follows the barista, and beeps for a number that became ready", ctx do
      socket = open(ctx.token)
      assert html(socket) =~ "Belum ada pesanan."

      [first, second] = [sell(ctx), sell(ctx)]
      socket = changed(socket, ctx)
      assert {shown(socket), pushed_events(socket)} == {{[], [1, 2]}, []}
      refute html(socket) =~ "Belum ada pesanan."

      finish(ctx, first)
      socket = changed(socket, ctx)
      assert {shown(socket), pushed_events(socket)} == {{[1], [2]}, [{"beep", %{type: "ok"}}]}
      assert pushed_events(info(socket, :tick)) == []

      undo(ctx, first)
      socket = changed(socket, ctx)
      assert {shown(socket), pushed_events(socket)} == {{[], [1, 2]}, []}

      finish(ctx, first)
      socket = changed(socket, ctx)
      assert [{"beep", _}] = pushed_events(socket)

      {:ok, _} = Sales.void_sale(first, ctx.cashier, "salah input")
      {:ok, _} = Sales.void_sale(second, ctx.cashier, "salah input")
      socket = changed(socket, ctx)
      assert pushed_events(socket) == []
      assert html(socket) =~ "Belum ada pesanan."

      # Opened with a number ready: silent.
      finish(ctx, sell(ctx))
      assert pushed_events(open(ctx.token)) == []
    end

    test "hears of the store's changes only", ctx do
      open(ctx.token)
      sell(ctx)
      assert_received {:barista_changed, id} when id == ctx.store.id

      Barista.changed(ctx.store.id + 1)
      refute_received {:barista_changed, _id}
    end

    test "a number leaves ten minutes after Selesai", ctx do
      sale = sell(ctx)
      finish(ctx, sale)
      socket = open(ctx.token)
      assert shown(socket) == {[1], []}

      set(sale, done_at: ago(601))
      assert html(info(socket, :tick)) =~ "Belum ada pesanan."
    end

    test "goes dark when its link is replaced or its store closes", ctx do
      finish(ctx, sell(ctx))
      socket = open(ctx.token)
      assert shown(socket) == {[1], []}

      {:ok, store} = Stores.set_store_active(ctx.store, false)
      socket = info(socket, :tick)
      assert html(socket) =~ @dead
      assert shown(socket) == :nothing

      # Back as if just opened.
      {:ok, _} = Stores.set_store_active(store, true)
      socket = info(socket, :tick)
      assert {shown(socket), pushed_events(socket)} == {{[1], []}, []}

      {:ok, _} = QueueScreen.new_link(ctx.admin, ctx.store.id)
      socket = changed(socket, ctx)
      assert html(socket) =~ @dead
      refute html(socket) =~ "Kedai Contoh"
    end

    test "opened with a dead link, it comes on when the link works, and follows", ctx do
      finish(ctx, sell(ctx))
      sale = sell(ctx)
      {:ok, store} = Stores.set_store_active(ctx.store, false)
      socket = open(ctx.token)
      assert html(socket) =~ @dead

      {:ok, _} = Stores.set_store_active(store, true)
      socket = info(socket, :tick)
      assert {shown(socket), pushed_events(socket)} == {{[1], [2]}, []}

      # Listens once, however often it looked.
      info(info(socket, :tick), :tick)
      finish(ctx, sale)
      assert_received {:barista_changed, _id}
      refute_received {:barista_changed, _id}
    end

    @tag :capture_log
    test "keeps its numbers while the database is away, and calls what it missed", ctx do
      [first, second] = [sell(ctx), sell(ctx)]
      finish(ctx, first)
      socket = open(ctx.token)
      refute away?(socket)

      socket = without_database(fn -> info(socket, :tick) end)
      assert {shown(socket), pushed_events(socket)} == {{[1], [2]}, []}
      assert away?(socket)
      socket = without_database(fn -> changed(socket, ctx) end)
      assert away?(socket)

      finish(ctx, second)
      socket = info(socket, :tick)
      assert {shown(socket), away?(socket)} == {{[2, 1], []}, false}
      assert [{"beep", _}] = pushed_events(socket)
    end

    @tag :capture_log
    test "opened while the database is away, it waits for it", ctx do
      finish(ctx, sell(ctx))
      socket = without_database(fn -> open(ctx.token) end)
      assert away?(socket)
      refute html(socket) =~ @dead

      socket = info(socket, :tick)
      assert {shown(socket), away?(socket)} == {{[1], []}, false}
      assert pushed_events(socket) == []
    end

    test "yesterday's number 1 isn't today's", ctx do
      [yesterday, today] = [sell(ctx), sell(ctx)]
      set(yesterday, day: Date.add(yesterday.barista_order.day, -1))
      finish(ctx, yesterday)
      socket = open(ctx.token)

      set(today, number: 1)
      finish(ctx, today)
      socket = changed(socket, ctx)
      assert [{"beep", _}] = pushed_events(socket)
      assert shown(socket) == {[1, 1], []}
    end

    test "shows 8 ready and 20 in the making; one that comes into view doesn't beep", ctx do
      sales = for _ <- 1..21, do: sell(ctx)
      socket = open(ctx.token)
      assert shown(socket) == {[], Enum.to_list(1..20)}
      assert html(socket) =~ "+1 lagi"

      for {sale, index} <- Enum.with_index(Enum.take(sales, 9)),
          do: set(sale, status: "done", done_at: ago(100 - index))

      socket = open(ctx.token)
      assert shown(socket) == {Enum.to_list(9..2//-1), Enum.to_list(10..21)}
      assert html(socket) =~ "+1 lagi"

      undo(ctx, Enum.at(sales, 8))
      socket = changed(socket, ctx)
      assert shown(socket) == {Enum.to_list(8..1//-1), Enum.to_list(9..21)}
      refute html(socket) =~ ~r{\+\d+ lagi}
      assert pushed_events(socket) == []
    end

    # app.js beeps for a number that became ready while the connection was down.
    test "tells the sound button which numbers are ready", ctx do
      finish(ctx, sell(ctx))
      sale = sell(ctx)
      html = html(open(ctx.token))
      day = Date.to_iso8601(sale.barista_order.day)
      assert [[_, key]] = Regex.scan(~r{<li[^>]*data-order="([^"]+)"[^>]*data-beeps}, html)
      assert key == "#{day}-1"
      assert length(Regex.scan(~r/data-order|data-beeps/, html)) == 2
    end

    # Else the ninth would sound when a reconnect brings it into view.
    test "also of the ready ones there is no room for", ctx do
      sales = for _ <- 1..10, do: sell(ctx)
      set(sales, status: "done", done_at: ago(5))
      html = html(open(ctx.token))
      assert length(Regex.scan(~r/data-order=/, html)) == 10
      assert length(Regex.scan(~r/data-beeps/, html)) == 8
    end
  end
end
