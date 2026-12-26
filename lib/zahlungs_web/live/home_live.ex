defmodule ZahlungsWeb.HomeLive do
  @moduledoc """
  Home: the first screen after logging in, different per role. Both get a
  greeting and their own shift (is one open, and what it has sold).

  An admin gets `Zahlungs.Home.admin_overview/2`: today's sales (per store on
  "all stores"), "Perlu tindakan" (waiting table orders first), the open
  shifts, small catalog cards and the lowest stock. A cashier gets big
  shortcuts that fit their store and one line of the store's sales today.
  Waiting table orders are kept current through `TableOrders.subscribe/1`.
  """
  use ZahlungsWeb, :live_view

  alias Zahlungs.{Catalog, Home, LocalTime, Sales, Services, Shifts, Stores, TableOrders, Tables}
  alias ZahlungsWeb.WalletLevel

  @low_stock_threshold 5
  # How many low stock products the admin's list shows; the rest are one link away.
  @low_stock_shown 5
  # How often an admin's Home recounts the waiting table orders.
  @table_orders_tick_ms 60_000

  @impl true
  def mount(_params, _session, socket) do
    scope = socket.assigns.current_scope
    admin? = socket.assigns.current_user.role == "admin"
    overview = if admin?, do: Home.admin_overview(scope)
    summary = if overview, do: overview.sales_today, else: Sales.sales_summary_today(scope)

    {:ok,
     socket
     |> assign(:page_title, "Beranda")
     |> assign(:greeting, greeting(LocalTime.now(scope.store).hour))
     |> assign(:store_label, (scope.store && scope.store.name) || "Semua toko")
     |> assign(:admin?, admin?)
     |> assign(:only_cash?, only_cash?(socket.assigns.current_user))
     |> assign(:overview, overview)
     |> assign_catalog(scope, overview)
     |> assign_shortcuts(scope, admin?)
     |> subscribe_table_orders(scope, admin?)
     |> assign(:sales_today_total, ZahlungsWeb.CoreComponents.format_money(summary.total))
     |> assign(:sales_today_count, summary.count)
     |> assign_shift()}
  end

  # The catalog figures are an admin's: a cashier's home reads none of them.
  defp assign_catalog(socket, _scope, nil), do: socket

  defp assign_catalog(socket, scope, overview) do
    socket
    |> assign_products_card(scope, overview.coffee?)
    |> assign(
      low_stock: overview.actions[:low_stock],
      low_stock_products:
        Catalog.list_low_stock_products(scope, @low_stock_threshold, limit: @low_stock_shown),
      categories: Catalog.count_categories()
    )
  end

  # A coffee shop thinks in menu items: its card counts those and notes the
  # goods it also sells. A retail store counts every active product.
  defp assign_products_card(socket, scope, true = _coffee?) do
    goods = Catalog.count_products(scope, active: true, kind: "goods")

    assign(socket,
      products_label: "Menu aktif",
      active_products: Catalog.count_products(scope, active: true, kind: "menu"),
      products_hint: if(goods > 0, do: "+ #{goods} barang")
    )
  end

  defp assign_products_card(socket, scope, false = _coffee?) do
    assign(socket,
      products_label: "Produk aktif",
      active_products: Catalog.count_products(scope, active: true),
      products_hint: nil
    )
  end

  # Home follows the table orders of the stores it shows: an admin's store, or
  # every store of the organization (retail stores never broadcast); a
  # cashier's store when it is a coffee store.
  defp subscribe_table_orders(socket, scope, admin?) do
    if connected?(socket) do
      Enum.each(table_order_stores(socket, scope, admin?), &TableOrders.subscribe/1)

      # The oldest wait grows without any order changing: an admin's page
      # looks again every minute so "terlama" shows up on time.
      if admin?, do: :timer.send_interval(@table_orders_tick_ms, :table_orders_tick)
    end

    socket
  end

  defp table_order_stores(_socket, %{store: nil}, true), do: Stores.store_ids()
  defp table_order_stores(_socket, %{store: store}, true), do: [store.id]

  defp table_order_stores(socket, %{store: store}, false),
    do: if(socket.assigns.coffee?, do: [store.id], else: [])

  # "Tidak pakai pesan meja": the store takes no table orders; the context
  # checks the role again. Whatever the answer, the card shows what is true now.
  @impl true
  def handle_event("skip_table_setup", %{"id" => id}, %{assigns: %{admin?: true}} = socket) do
    socket =
      case Tables.skip_setup(socket.assigns.current_user, id) do
        {:ok, _store} -> socket
        {:error, _reason} -> put_flash(socket, :error, "Tidak bisa diubah.")
      end

    table_setup = Tables.needing_setup(socket.assigns.current_scope)
    {:noreply, assign(socket, :overview, %{socket.assigns.overview | table_setup: table_setup})}
  end

  @impl true
  def handle_info(:table_orders_tick, socket), do: recount_table_orders(socket)

  def handle_info({:table_orders_changed, _store_id}, %{assigns: %{admin?: true}} = socket),
    do: recount_table_orders(socket)

  def handle_info({:table_orders_changed, _store_id}, socket),
    do: {:noreply, assign_shortcuts(socket, socket.assigns.current_scope, false)}

  defp recount_table_orders(socket) do
    scope = socket.assigns.current_scope
    waiting = TableOrders.waiting(scope)

    overview =
      socket.assigns.overview
      |> Map.update!(:actions, &Keyword.put(&1, :table_orders, waiting.count))
      |> Map.put(:table_orders_oldest, waiting.oldest_seconds)

    {:noreply, assign(socket, :overview, overview)}
  end

  # A cashier's shortcuts fit their store: table orders in a coffee store,
  # services only where the store can sell them.
  defp assign_shortcuts(socket, _scope, true), do: socket

  defp assign_shortcuts(socket, scope, false) do
    store = scope.store
    coffee? = store != nil and Stores.business_type(store) == "coffee"
    waiting = if coffee?, do: TableOrders.waiting(scope).count, else: 0

    socket
    |> assign(:coffee?, coffee?)
    |> assign(:table_orders_waiting, waiting)
    |> assign(:shortcuts, cashier_shortcuts(store, coffee?, waiting))
  end

  defp cashier_shortcuts(store, coffee?, waiting) do
    services? = store != nil and Services.sales_channel(store) != nil

    [{"Kasir", ~p"/cashier"}] ++
      if(coffee?,
        do: [
          {"Pesanan meja (#{waiting})", ~p"/cashier?pesanan=1"},
          {"Layar barista", ~p"/barista"}
        ],
        else: []
      ) ++
      if(services?,
        do: [
          {"Layanan", ~p"/services"},
          {"Riwayat layanan", ~p"/services/history"},
          {"Komisi saya", ~p"/commissions"}
        ],
        else: [{"Penjualan", ~p"/sales"}]
      )
  end

  # What each "Perlu tindakan" count is called, and where it is dealt with.
  defp action_row(:table_orders), do: {"Pesanan meja menunggu", ~p"/cashier?pesanan=1"}
  defp action_row(:long_shifts), do: {"Shift terbuka lebih dari 24 jam", ~p"/shifts"}
  defp action_row(:refunds_due), do: {"Layanan menunggu dikembalikan", ~p"/services"}
  defp action_row(:in_review), do: {"Layanan perlu keputusan admin", ~p"/admin/deposits"}

  defp action_row(:overdue_receivables),
    do: {"Pelanggan dengan piutang lewat jatuh tempo", ~p"/reports/receivables?overdue=true"}

  defp action_row(:low_stock), do: {"Produk stok menipis", ~p"/reports/stock"}

  # A table order waiting longer than this is pointed out.
  defp long_wait?(seconds), do: is_integer(seconds) and seconds > 600

  defp pending_actions(actions), do: Enum.filter(actions, fn {_key, count} -> count > 0 end)

  # The user's own open shift, wherever it is, and what it has sold so far.
  defp assign_shift(socket) do
    case Shifts.current_shift(socket.assigns.current_user) do
      nil ->
        assign(socket, shift: nil, shift_store: nil, shift_summary: nil, shift_age: nil)

      shift ->
        age = NaiveDateTime.diff(NaiveDateTime.utc_now(), shift.opened_at)

        assign(socket,
          shift: shift,
          shift_store: Stores.get_store!(shift.store_id),
          shift_summary: Shifts.shift_summary(shift),
          shift_age: age
        )
    end
  end

  @doc "The greeting for an hour of the shop's day (0-23)."
  def greeting(hour) when hour in 5..10, do: "Selamat pagi"
  def greeting(hour) when hour in 11..14, do: "Selamat siang"
  def greeting(hour) when hour in 15..17, do: "Selamat sore"
  def greeting(_hour), do: "Selamat malam"

  @doc """
  How long something has lasted, in words: `baru saja`, `45 mnt`,
  `3 jam 40 mnt`, `2 hari 5 jam` (minutes are dropped once it is days).
  """
  def duration_label(seconds) when seconds < 60, do: "baru saja"

  def duration_label(seconds) do
    minutes = div(seconds, 60)
    hours = div(minutes, 60)

    case {div(hours, 24), rem(hours, 24), rem(minutes, 60)} do
      {0, 0, m} -> "#{m} mnt"
      {0, h, 0} -> "#{h} jam"
      {0, h, m} -> "#{h} jam #{m} mnt"
      {d, 0, _} -> "#{d} hari"
      {d, h, _} -> "#{d} hari #{h} jam"
    end
  end

  @months ~w(Jan Feb Mar Apr Mei Jun Jul Agu Sep Okt Nov Des)

  # The person's name, or their email when none was given.
  defp display_name(%{name: name, email: email}) do
    case name && String.trim(name) do
      value when value in [nil, ""] -> email
      value -> value
    end
  end

  # The time the shift opened; with the date as well when that was not today,
  # so a shift left open overnight isn't mistaken for this morning's.
  defp opened_at(shift, store) do
    local = LocalTime.to_local(shift.opened_at, store)
    time = Calendar.strftime(local, "%H:%M")

    if NaiveDateTime.to_date(local) == LocalTime.today(store) do
      time
    else
      "#{local.day} #{Enum.at(@months, local.month - 1)} #{time}"
    end
  end

  # An organization that has turned on nothing but cash (a new one's default).
  defp only_cash?(%{organization_id: nil}), do: false

  defp only_cash?(%{organization_id: org_id}),
    do: Zahlungs.Organizations.payment_methods(org_id) == ["cash"]

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      {@greeting}, {display_name(@current_user)}
      <:subtitle>{@store_label}</:subtitle>
    </.header>

    <section
      id="shift-card"
      class={[
        "mt-6 rounded-lg border p-5",
        @shift && "border-green-300 bg-green-50",
        !@shift && "border-gray-200 bg-gray-50"
      ]}
    >
      <div :if={@shift}>
        <p class="flex items-center gap-2 text-sm font-medium text-green-800">
          <span class="h-2.5 w-2.5 rounded-full bg-green-600" aria-hidden="true"></span>
          Shift terbuka sejak {opened_at(@shift, @shift_store)} ({duration_label(@shift_age)}) · {@shift_store.name}
        </p>
        <p class="mt-3 text-sm text-gray-600">Penjualan Anda di shift ini</p>
        <p class="text-2xl font-semibold text-gray-800">
          {format_money(@shift_summary.sales_total)}
          <span class="text-sm font-normal text-gray-500">· {@shift_summary.transactions} transaksi</span>
        </p>
        <div class="mt-4 flex flex-wrap items-center gap-3">
          <.link navigate={~p"/cashier"} class="btn btn-primary inline-flex items-center">
            Lanjut berjualan
          </.link>
          <.link navigate={~p"/shifts/#{@shift.id}"} class="chip">Detail shift</.link>
        </div>
      </div>

      <div :if={is_nil(@shift) and @current_scope.store}>
        <p class="font-medium text-gray-800">Belum ada shift</p>
        <p class="mt-1 text-sm text-gray-600">
          Buka shift dulu (isi kas awal) untuk mulai berjualan.
        </p>
        <.link navigate={~p"/cashier"} class="btn btn-primary mt-4 inline-flex items-center">
          Buka shift
        </.link>
      </div>

      <div :if={is_nil(@shift) and is_nil(@current_scope.store)}>
        <p class="font-medium text-gray-800">Belum ada shift</p>
        <p class="mt-1 text-sm text-gray-600">
          Pilih toko di bilah atas untuk membuka shift.
        </p>
      </div>
    </section>

    <.admin_overview :if={@admin?} overview={@overview} scope={@current_scope} />

    <div :if={@admin?} class="mt-6 grid grid-cols-2 gap-4 lg:grid-cols-4">
      <.stat_card
        id="card-products"
        label={@products_label}
        value={@active_products}
        hint={@products_hint}
        accent="text-blue-600"
        navigate={~p"/products"}
      />
      <.stat_card
        id="card-categories"
        label="Kategori"
        value={@categories}
        accent="text-gray-700"
        navigate={~p"/categories"}
      />
    </div>

    <nav :if={!@admin?} id="cashier-shortcuts" class="mt-6 grid grid-cols-2 gap-3 sm:grid-cols-4" aria-label="Pintasan">
      <.link
        :for={{label, path} <- @shortcuts}
        navigate={path}
        class="flex min-h-12 items-center justify-center rounded-lg border border-green-300 bg-white px-3 py-3 text-center font-medium text-green-800 shadow-sm hover:bg-green-50"
      >
        {label}
      </.link>
    </nav>

    <p :if={!@admin?} id="store-sales" class="mt-6 text-sm text-gray-600">
      Penjualan toko hari ini:
      <span class="font-semibold text-gray-800">{@sales_today_total}</span>
      · {@sales_today_count} transaksi
    </p>

    <div
      :if={@admin? and @low_stock_products != []}
      id="low-stock-list"
      class="mt-8 rounded-lg border border-amber-200 bg-amber-50 p-4"
    >
      <h3 class="font-semibold text-amber-800">Stok menipis — perlu restock</h3>
      <ul class="mt-2 divide-y divide-amber-100">
        <li :for={product <- @low_stock_products} class="flex justify-between py-1 text-sm">
          <span class="text-gray-700">{product.name} <span class="text-gray-400">({product.sku})</span></span>
          <span class="font-medium text-amber-700">sisa {product.stock}</span>
        </li>
      </ul>
      <div class="mt-3 flex flex-wrap gap-4 text-sm">
        <.link
          :if={@low_stock > length(@low_stock_products)}
          navigate={~p"/reports/stock"}
          class="text-blue-600 hover:underline"
        >
          Lihat semua ({@low_stock}) <span aria-hidden="true">→</span>
        </.link>
        <.link navigate={~p"/products"} class="text-blue-600 hover:underline">
          Kelola produk <span aria-hidden="true">→</span>
        </.link>
      </div>
    </div>

    <div :if={@admin? and @only_cash?} id="payment-methods-hint" class="mt-8 rounded-lg border border-blue-200 bg-blue-50 p-4">
      <p class="text-sm text-gray-700">
        Baru menerima tunai. QRIS, kartu, transfer, dan piutang (kasbon) bisa diaktifkan.
      </p>
      <.link navigate={~p"/admin/payment-methods"} class="mt-2 inline-block text-sm text-blue-600 hover:underline">
        Atur metode pembayaran →
      </.link>
    </div>

    <h3 :if={@admin?} class="mt-8 font-semibold text-gray-700">Pintasan</h3>
    <div :if={@admin?} class="mt-3 flex flex-wrap gap-2">
      <.link navigate={~p"/catalog"} class="chip">Katalog</.link>
      <.link navigate={~p"/users/settings"} class="chip">Profil</.link>
      <.link navigate={~p"/products"} class="chip">Kelola produk</.link>
      <.link navigate={~p"/categories"} class="chip">Kelola kategori</.link>
    </div>
    """
  end

  attr :overview, :map, required: true
  attr :scope, :map, required: true

  # Today's sales, what needs doing, and the open shifts: an admin's view.
  defp admin_overview(assigns) do
    assigns = assign(assigns, :pending, pending_actions(assigns.overview.actions))

    ~H"""
    <section id="sales-today" class="mt-6 rounded-lg border border-gray-200 p-5">
      <h3 class="font-semibold text-gray-700">Penjualan hari ini</h3>
      <.link navigate={~p"/sales"} class="mt-2 block hover:underline">
        <span class="text-3xl font-semibold text-green-600">
          {format_money(@overview.sales_today.total)}
        </span>
        <span class="text-sm text-gray-500">· {@overview.sales_today.count} transaksi</span>
      </.link>
      <table :if={@overview.sales_by_store} class="mt-4 w-full text-sm">
        <thead>
          <tr class="text-left text-gray-500">
            <th class="py-1 font-normal">Toko</th>
            <th class="py-1 text-right font-normal">Total</th>
            <th class="py-1 text-right font-normal">Transaksi</th>
          </tr>
        </thead>
        <tbody class="divide-y divide-gray-100">
          <tr :for={row <- @overview.sales_by_store}>
            <td class="py-1 text-gray-800">{row.store.name}</td>
            <td class="py-1 text-right text-gray-800">{format_money(row.total)}</td>
            <td class="py-1 text-right text-gray-600">{row.count}</td>
          </tr>
        </tbody>
      </table>
    </section>

    <section id="needs-action" class="mt-6 rounded-lg border border-gray-200 p-5">
      <h3 class="font-semibold text-gray-700">Perlu tindakan</h3>
      <p :if={@pending == [] and is_nil(@overview.wallet.level)} class="mt-2 text-sm text-gray-600">Tidak ada yang perlu diurus.</p>
      <ul :if={@pending != [] or @overview.wallet.level} class="mt-2 divide-y divide-gray-100">
        <li :if={@overview.wallet.level}>
          <.link
            navigate={~p"/admin/service-balance"}
            class="flex min-h-12 items-center gap-3 py-2 text-sm hover:bg-amber-50"
          >
            <span class="min-w-8 rounded-full bg-amber-100 px-2 py-0.5 text-center font-semibold text-amber-800" aria-hidden="true">
              !
            </span>
            <span class="text-gray-800">
              {WalletLevel.text(@overview.wallet.level, @overview.wallet.balance)}
            </span>
          </.link>
        </li>
        <li :for={{key, count} <- @pending}>
          <.link
            navigate={elem(action_row(key), 1)}
            class="flex min-h-12 items-center gap-3 py-2 text-sm hover:bg-amber-50"
          >
            <span class="min-w-8 rounded-full bg-amber-100 px-2 py-0.5 text-center font-semibold text-amber-800">
              {count}
            </span>
            <span class="text-gray-800">
              {elem(action_row(key), 0)}
              <span
                :if={key == :table_orders and long_wait?(@overview.table_orders_oldest)}
                class="text-amber-700"
              >
                · terlama {duration_label(@overview.table_orders_oldest)}
              </span>
            </span>
          </.link>
        </li>
      </ul>
    </section>
    <section
      :if={@overview.table_setup != []}
      id="table-setup"
      class="mt-6 rounded-lg border border-green-200 bg-green-50 p-5"
    >
      <h3 class="font-semibold text-gray-700">Siapkan pesan meja</h3>
      <ul class="mt-2 divide-y divide-green-100">
        <li :for={store <- @overview.table_setup} class="py-3 text-sm">
          <p class="text-gray-800">
            {store.name} belum punya meja. Pelanggan bisa memesan sendiri lewat QR di meja.
          </p>
          <div class="mt-2 flex flex-wrap gap-2">
            <.link
              navigate={~p"/admin/stores/#{store.id}/tables"}
              class="rounded-full bg-green-700 px-4 py-2 font-medium text-white hover:bg-green-800"
            >
              Atur meja & QR
            </.link>
            <button
              type="button"
              phx-click="skip_table_setup"
              phx-value-id={store.id}
              class="rounded-full border border-gray-300 px-4 py-2 text-gray-700 hover:bg-white"
            >
              Tidak pakai pesan meja
            </button>
          </div>
        </li>
      </ul>
    </section>

    <section id="open-shifts" class="mt-6 rounded-lg border border-gray-200 p-5">
      <h3 class="font-semibold text-gray-700">Shift yang masih buka</h3>
      <p :if={@overview.open_shifts == []} class="mt-2 text-sm text-gray-600">
        Tidak ada shift yang buka.
      </p>
      <ul :if={@overview.open_shifts != []} class="mt-2 divide-y divide-gray-100">
        <li :for={row <- @overview.open_shifts}>
          <.link
            navigate={~p"/shifts/#{row.shift.id}"}
            class="flex min-h-12 flex-wrap items-center justify-between gap-2 py-2 text-sm hover:bg-gray-50"
          >
            <span class="text-gray-800">
              {display_name(row.shift.user)}
              <span :if={is_nil(@scope.store)} class="text-gray-500">· {row.shift.store.name}</span>
            </span>
            <span class={if row.long?, do: "font-medium text-amber-700", else: "text-gray-600"}>
              sejak {opened_at(row.shift, row.shift.store)} ({duration_label(row.seconds)})
              <span :if={row.long?}>· lebih dari 24 jam</span>
            </span>
          </.link>
        </li>
      </ul>
    </section>

    <section
      :if={is_list(@overview.top_today)}
      id="top-today"
      class="mt-6 rounded-lg border border-gray-200 p-5"
    >
      <h3 class="font-semibold text-gray-700">Terlaris hari ini</h3>
      <p :if={@overview.top_today == []} class="mt-2 text-sm text-gray-600">
        Belum ada penjualan hari ini.
      </p>
      <ul :if={@overview.top_today != []} class="mt-2 divide-y divide-gray-100">
        <li
          :for={row <- @overview.top_today}
          class="flex items-center justify-between gap-3 py-2 text-sm"
        >
          <span class="text-gray-800">{row.name || "-"}</span>
          <span class="text-gray-600">
            <span class="font-semibold text-gray-800">{row.quantity}×</span>
            · {format_money(row.revenue)}
          </span>
        </li>
      </ul>
      <.link navigate={~p"/reports/sales"} class="mt-3 inline-block text-sm text-green-700 hover:underline">
        Lihat laporan →
      </.link>
    </section>
    """
  end

  attr :id, :string, required: true
  attr :label, :string, required: true
  attr :value, :any, required: true
  attr :accent, :string, default: "text-gray-800"
  attr :hint, :string, default: nil
  attr :navigate, :string, default: nil, doc: "where the card leads; a plain card when nil"

  defp stat_card(%{navigate: nil} = assigns) do
    ~H"""
    <div id={@id} class="rounded-lg border border-gray-200 p-5 shadow-sm">
      <.stat_body label={@label} value={@value} accent={@accent} hint={@hint} />
    </div>
    """
  end

  defp stat_card(assigns) do
    ~H"""
    <.link
      id={@id}
      navigate={@navigate}
      class="block rounded-lg border border-gray-200 p-5 shadow-sm transition hover:border-green-600 hover:shadow"
    >
      <.stat_body label={@label} value={@value} accent={@accent} hint={@hint} />
    </.link>
    """
  end

  attr :label, :string, required: true
  attr :value, :any, required: true
  attr :accent, :string, required: true
  attr :hint, :string, default: nil

  defp stat_body(assigns) do
    ~H"""
    <p class="text-sm text-gray-500">{@label}</p>
    <p class={["mt-2 text-3xl font-semibold", @accent]}>{@value}</p>
    <p :if={@hint} class="mt-1 text-xs text-gray-500">{@hint}</p>
    """
  end
end
