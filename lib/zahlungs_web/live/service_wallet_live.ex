defmodule ZahlungsWeb.ServiceWalletLive do
  @moduledoc """
  "Saldo layanan": the prepaid service balance of the admin's own organization
  and its entries, read only. The organization comes from the signed-in user,
  never from the params. The platform operator writes it
  (`PlatformLive.Balances`).
  """
  use ZahlungsWeb, :live_view

  import ZahlungsWeb.ServiceWalletEntries, only: [assign_page: 3, entries: 1]

  alias Zahlungs.ServiceWallets

  @impl true
  def mount(_params, _session, socket) do
    organization_id = socket.assigns.current_scope.user.organization_id
    if connected?(socket), do: ServiceWallets.subscribe(organization_id)

    {:ok,
     socket
     |> assign(page_title: "Saldo layanan", organization_id: organization_id, page: 1)
     |> load()}
  end

  @impl true
  def handle_event("page", %{"to" => to}, socket),
    do: {:noreply, assign_page(socket, socket.assigns.organization_id, to)}

  @impl true
  def handle_info({:service_wallet_changed, _organization_id}, socket),
    do: {:noreply, load(socket)}

  defp load(socket) do
    id = socket.assigns.organization_id

    socket
    |> assign(:balance, ServiceWallets.balance(id))
    |> assign_page(id, socket.assigns.page)
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div class="md3 -m-6 rounded-xl bg-surface p-4 text-on-surface sm:p-6">
      <.md_button variant="text" navigate={~p"/admin/deposits"} class="-ml-3">
        <:icon><.md_icon name="arrow_back" class="size-5" /></:icon>
        Deposit
      </.md_button>

      <h1 class="mt-2 text-title-lg">Saldo layanan</h1>
      <p
        id="wallet-balance"
        class={["mt-1 text-headline-sm tabular-nums", Decimal.negative?(@balance) && "text-error"]}
      >
        {format_price(@balance)}
      </p>
      <p class="mt-3 max-w-xl rounded-md3-md bg-surface-container-highest px-4 py-2 text-body-md text-on-surface-variant">
        Saldo ini belum dipakai untuk layanan. Layanan masih memotong akun deposit Anda sendiri.
      </p>

      <h2 class="mt-6 text-title-md">Mutasi</h2>
      <p :if={@total == 0} class="mt-2 text-body-md text-on-surface-variant">Belum ada saldo.</p>
      <.entries entries={@entries} page={@page} total={@total} store={@current_scope.store} />
    </div>
    """
  end
end
