defmodule ZahlungsWeb.PaymentMethodLive do
  @moduledoc """
  The payment methods the organization takes (`/admin/payment-methods`, admin
  only), in every store: goods, services and repayments. Cash is always on.
  """
  use ZahlungsWeb, :live_view

  alias Zahlungs.{Organizations, TransferAccounts}
  alias Zahlungs.TransferAccounts.Account

  @hints %{
    "cash" => "Selalu aktif",
    "qris" => "Dicatat saja; uang masuk lewat QRIS toko Anda",
    "card" => "Dicatat saja, lewat mesin EDC toko Anda",
    "transfer" => "Dicatat saja; pelanggan mentransfer ke rekening di bawah",
    "credit" => "Kasbon pelanggan, hanya di Kasir. Mematikannya tidak menghapus utang yang ada."
  }

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(page_title: "Metode pembayaran", account_form: nil, editing: nil)
     |> load()}
  end

  # With every box empty the browser sends no "methods" at all.
  @impl true
  def handle_event("save", params, socket) do
    methods = List.wrap(params["methods"])

    case Organizations.set_payment_methods(socket.assigns.current_user, methods) do
      {:ok, _organization} ->
        {:noreply, socket |> load() |> put_flash(:info, "Metode pembayaran disimpan.")}

      {:error, :not_admin} ->
        {:noreply, put_flash(socket, :error, "Hanya admin yang bisa mengubah metode pembayaran.")}
    end
  end

  def handle_event("new_account", _params, socket),
    do: {:noreply, open_form(socket, %Account{})}

  def handle_event("edit_account", %{"id" => id}, socket),
    do: {:noreply, open_form(socket, TransferAccounts.get!(id))}

  def handle_event("close_account", _params, socket),
    do: {:noreply, assign(socket, account_form: nil, editing: nil)}

  def handle_event("save_account", %{"account" => attrs}, socket) do
    user = socket.assigns.current_user

    result =
      case socket.assigns.editing do
        %Account{id: nil} -> TransferAccounts.create(user, attrs)
        account -> TransferAccounts.update(user, account, attrs)
      end

    case result do
      {:ok, _account} ->
        {:noreply,
         socket
         |> assign(account_form: nil, editing: nil)
         |> load()
         |> put_flash(:info, "Rekening disimpan.")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :account_form, to_form(changeset, as: :account))}

      {:error, :not_admin} ->
        {:noreply, not_admin(socket)}
    end
  end

  def handle_event("toggle_account", %{"id" => id}, socket) do
    account = TransferAccounts.get!(id)

    case TransferAccounts.set_active(socket.assigns.current_user, account, not account.active) do
      {:ok, _account} -> {:noreply, load(socket)}
      {:error, :not_admin} -> {:noreply, not_admin(socket)}
    end
  end

  defp open_form(socket, account) do
    assign(socket,
      editing: account,
      account_form: to_form(Account.changeset(account, %{}), as: :account)
    )
  end

  defp not_admin(socket) do
    socket
    |> assign(account_form: nil, editing: nil)
    |> put_flash(:error, "Hanya admin yang bisa mengubah rekening.")
  end

  # The boxes show what the admin ticked: Transfer stays ticked without an
  # account, or saving the page would turn it off.
  defp load(socket) do
    org_id = socket.assigns.current_user.organization_id
    on = Organizations.chosen_payment_methods(org_id)
    accounts = TransferAccounts.list()

    assign(socket,
      on: on,
      accounts: accounts,
      transfer_hidden?: "transfer" in on and not Enum.any?(accounts, & &1.active)
    )
  end

  defp hint(method), do: @hints[method]

  @impl true
  def render(assigns) do
    ~H"""
    <div class="md3 -m-6 rounded-xl bg-surface p-4 text-on-surface sm:p-6">
      <h1 class="text-title-lg">Metode pembayaran</h1>
      <p class="mt-1 text-body-md text-on-surface-variant">
        Berlaku di semua cabang: Kasir, Layanan, dan pelunasan piutang.
      </p>

      <form id="payment-methods" phx-submit="save" class="mt-4 max-w-xl">
        <div class="divide-y divide-outline-variant rounded-md3-lg bg-surface-container-lowest">
          <label
            :for={{method, label} <- Organizations.all_payment_methods()}
            class={[
              "flex min-h-[64px] items-center gap-4 px-4 py-3",
              (method == "cash" && "cursor-not-allowed") || "cursor-pointer"
            ]}
          >
            <input
              type="checkbox"
              name="methods[]"
              value={method}
              checked={method in @on}
              disabled={method == "cash"}
              class="h-5 w-5 shrink-0 accent-primary"
            />
            <span class="min-w-0">
              <span class="block text-title-sm">{label}</span>
              <span class="block text-body-sm text-on-surface-variant">{hint(method)}</span>
            </span>
          </label>
        </div>

        <.md_button type="submit" phx-disable-with="Menyimpan..." class="mt-4">Simpan</.md_button>
      </form>

      <section id="transfer-accounts" class="mt-8 max-w-xl">
        <div class="flex items-center justify-between gap-4">
          <h2 class="text-title-md">Rekening tujuan transfer</h2>
          <.md_button variant="tonal" type="button" phx-click="new_account">
            Tambah rekening
          </.md_button>
        </div>
        <p
          :if={@transfer_hidden?}
          class="mt-2 rounded-md3-md bg-warning-container px-4 py-2 text-body-md text-on-warning-container"
        >
          Transfer belum tampil di kasir: tambahkan rekening aktif.
        </p>
        <p :if={@accounts == []} class="mt-2 text-body-md text-on-surface-variant">
          Belum ada rekening.
        </p>
        <ul
          :if={@accounts != []}
          class="mt-3 divide-y divide-outline-variant rounded-md3-lg bg-surface-container-lowest"
        >
          <li :for={account <- @accounts} id={"account-#{account.id}"} class="flex items-center gap-3 px-4 py-3">
            <span class={["min-w-0 flex-1", !account.active && "opacity-60"]}>
              <span class="block text-title-sm">
                {account.bank_name}
                <.md_badge :if={!account.active}>Nonaktif</.md_badge>
              </span>
              <span class="block text-body-md tabular-nums">{account.account_number}</span>
              <span class="block text-body-sm text-on-surface-variant">a.n. {account.account_holder}</span>
            </span>
            <.md_button variant="text" type="button" phx-click="edit_account" phx-value-id={account.id}>
              Ubah
            </.md_button>
            <.md_button variant="text" type="button" phx-click="toggle_account" phx-value-id={account.id}>
              {if account.active, do: "Nonaktifkan", else: "Aktifkan"}
            </.md_button>
          </li>
        </ul>
      </section>

      <.md_dialog :if={@account_form} id="account-dialog" show on_cancel={JS.push("close_account")}>
        <:title>{if @editing.id, do: "Ubah rekening", else: "Tambah rekening"}</:title>
        <.form for={@account_form} id="account-form" phx-submit="save_account" class="mt-4 space-y-3">
          <.md_text_field
            name={@account_form[:bank_name].name}
            value={@account_form[:bank_name].value}
            label="Nama bank"
            maxlength="50"
            errors={field_errors(@account_form[:bank_name])}
          />
          <.md_text_field
            name={@account_form[:account_number].name}
            value={@account_form[:account_number].value}
            label="Nomor rekening"
            inputmode="numeric"
            errors={field_errors(@account_form[:account_number])}
          />
          <.md_text_field
            name={@account_form[:account_holder].name}
            value={@account_form[:account_holder].value}
            label="Atas nama"
            maxlength="100"
            errors={field_errors(@account_form[:account_holder])}
          />
          <div class="flex justify-end gap-2 pt-2">
            <.md_button variant="text" type="button" phx-click="close_account">Batal</.md_button>
            <.md_button type="submit" phx-disable-with="Menyimpan...">Simpan</.md_button>
          </div>
        </.form>
      </.md_dialog>
    </div>
    """
  end

  defp field_errors(field) do
    if Phoenix.Component.used_input?(field) or field.form.source.action,
      do: Enum.map(field.errors, &translate_error/1),
      else: []
  end
end
