defmodule ZahlungsWeb.Layouts do
  @moduledoc """
  This module holds different layouts used by your application.

  See the `layouts` directory for all templates available.
  The "root" layout is a skeleton rendered as part of the
  application router. The "app" layout is set as the default
  layout on both `use ZahlungsWeb, :controller` and
  `use ZahlungsWeb, :live_view`.
  """
  use ZahlungsWeb, :html

  embed_templates "layouts/*"

  @doc """
  The store the user is working in. An admin gets a switcher (any active store,
  or all of them); a cashier just sees the name of their store. Either one
  shrinks when the bar runs out of room, so the Menu button beside it stays on
  screen.
  """
  attr :scope, :map, required: true

  def store_switcher(assigns) do
    assigns = assign(assigns, :admin?, Zahlungs.Scope.admin?(assigns.scope))

    ~H"""
    <.form :if={@admin?} for={%{}} action={~p"/stores/select"} method="post" class="min-w-0">
      <input type="hidden" name="return_to" value="" />
      <select
        name="store_id"
        aria-label="Toko aktif"
        onchange="this.form.return_to.value = window.location.pathname; this.form.submit()"
        class="max-w-full rounded-md3-xs border-0 bg-surface-container-highest py-1 pl-2 pr-7 text-body-md text-on-surface focus:ring-1 focus:ring-primary"
      >
        <option value="all" selected={is_nil(@scope.store)} class="text-on-surface">Semua toko</option>
        <option
          :for={store <- Zahlungs.Stores.list_active_stores()}
          value={store.id}
          selected={@scope.store && @scope.store.id == store.id}
          class="text-gray-800"
        >
          {store.name}
        </option>
      </select>
    </.form>
    <span
      :if={not @admin? and @scope.store}
      title={@scope.store.name}
      class="min-w-0 truncate rounded-md3-sm bg-secondary-container px-2 py-1 text-body-md text-on-secondary-container"
    >
      {@scope.store.name}
    </span>
    """
  end

  @doc """
  The cashier's everyday screens, shown in the top bar from tablet width up.
  Admin and account links are in `menu_drawer/1`.
  """
  attr :current_user, :map, required: true
  attr :path, :string, default: nil, doc: "the page's path, to mark its link as the current one"

  def primary_nav(assigns) do
    ~H"""
    <nav id="primary-nav" class="hidden items-center gap-1 md:flex" aria-label="Utama">
      <.link
        :for={{label, path} <- primary_links(@current_user)}
        href={path}
        class="nav-tap"
        aria-current={current?(path, @path) && "page"}
      >
        {label}
      </.link>
    </nav>
    """
  end

  # A link is current on its own page and the pages below it (/services/history
  # is still Layanan). app.js does the same after a live navigation, which
  # doesn't render this layout again.
  defp current?(_link, nil), do: false
  defp current?(link, path), do: path == link or String.starts_with?(path, link <> "/")

  # The platform operator has no point of sale, only the platform pages.
  defp primary_links(%{role: "superadmin"}), do: platform_links()
  defp primary_links(_user), do: cashier_links()

  defp profile_path(%{role: "superadmin"}), do: ~p"/platform/profile"
  defp profile_path(_user), do: ~p"/users/settings"

  defp platform_links,
    do: [
      {"Organisasi", ~p"/platform/organizations"},
      {"Saldo usaha", ~p"/platform/balances"},
      {"Layanan pusat", ~p"/platform/services"},
      {"Monitoring", ~p"/platform/monitoring"},
      {"Awalan nomor", ~p"/platform/brands"}
    ]

  @doc """
  The full menu, grouped, in a drawer that slides in from the right. Opened by
  the Menu button in the root layout (Alpine `open`).
  """
  attr :current_user, :map, required: true
  attr :current_scope, :map, default: nil

  def menu_drawer(assigns) do
    ~H"""
    <aside
      id="menu-drawer"
      x-show="open"
      x-cloak
      @keydown.escape.window="open = false"
      class="fixed inset-y-0 right-0 z-50 flex w-72 max-w-full flex-col overflow-y-auto bg-white text-gray-800 shadow-xl"
      aria-label="Menu"
    >
      <div class="flex items-center justify-between border-b border-gray-200 px-4 py-3">
        <span class="font-semibold">Menu</span>
        <button type="button" class="drawer-link !w-auto" @click="open = false">Tutup</button>
      </div>

      <.menu_group :if={@current_user.role == "superadmin"} title="Platform" links={platform_links()} />
      <.menu_group
        :if={@current_user.role != "superadmin"}
        title="Kasir"
        links={
          [{"Beranda", ~p"/home"} | cashier_links()] ++
            barista_link(@current_scope) ++
            [{"Riwayat layanan", ~p"/services/history"}] ++ commission_link(@current_user)
        }
      />
      <.menu_group :if={@current_user.role == "admin"} title="Admin" links={admin_links()} />

      <div class="mt-auto border-t border-gray-200 px-2 py-3">
        <p class="px-3 text-xs font-semibold uppercase tracking-wide text-gray-500">Akun</p>
        <p class="truncate px-3 py-1 text-sm text-gray-500">{@current_user.email}</p>
        <.link href={profile_path(@current_user)} class="drawer-link">
          Profil
        </.link>
        <.form for={%{}} action={~p"/users/log_out"} method="delete">
          <button type="submit" class="drawer-link text-left text-red-700">Keluar</button>
        </.form>
      </div>
    </aside>
    """
  end

  attr :title, :string, required: true
  attr :links, :list, required: true

  defp menu_group(assigns) do
    ~H"""
    <div class="px-2 py-3">
      <p class="px-3 text-xs font-semibold uppercase tracking-wide text-gray-500">{@title}</p>
      <.link :for={{label, path} <- @links} href={path} class="drawer-link">{label}</.link>
    </div>
    """
  end

  defp cashier_links do
    [
      {"Kasir", ~p"/cashier"},
      {"Layanan", ~p"/services"},
      {"Penjualan", ~p"/sales"},
      {"Shift", ~p"/shifts"},
      {"Katalog", ~p"/catalog"}
    ]
  end

  defp barista_link(scope) do
    if Zahlungs.Barista.offered?(scope), do: [{"Layar barista", ~p"/barista"}], else: []
  end

  # Only a cashier earns commission (an admin has the report instead).
  defp commission_link(%{role: "cashier"}), do: [{"Komisi saya", ~p"/commissions"}]
  defp commission_link(_user), do: []

  defp admin_links do
    [
      {"Produk", ~p"/products"},
      {"Kategori", ~p"/categories"},
      {"Pengguna", ~p"/admin/users"},
      {"Toko", ~p"/admin/stores"},
      {"Daftar Cabang", ~p"/admin/stores/register"},
      {"Riwayat login", ~p"/admin/logins"},
      {"Pemasok", ~p"/admin/suppliers"},
      {"Pelanggan", ~p"/admin/customers"},
      {"Metode pembayaran", ~p"/admin/payment-methods"},
      {"Promo", ~p"/admin/promotions"},
      {"Produk layanan", ~p"/admin/services"},
      {"Saldo layanan", ~p"/admin/service-balance"},
      {"Laporan penjualan", ~p"/reports/sales"},
      {"Laporan stok", ~p"/reports/stock"},
      {"Laporan titipan", ~p"/reports/consignment"},
      {"Laporan layanan", ~p"/reports/services"},
      {"Komisi kasir", ~p"/reports/commissions"},
      {"Laporan piutang", ~p"/reports/receivables"},
      {"Rekap harian", ~p"/reports/daily-z"}
    ]
  end
end
