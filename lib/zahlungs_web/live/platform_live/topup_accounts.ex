defmodule ZahlungsWeb.PlatformLive.TopupAccounts do
  @moduledoc """
  The platform operator's "Rekening tujuan": the bank accounts organizations
  transfer to for their service balance. One form adds an account, or changes
  the one in `editing`; saving empties it. While none is active no
  organization can ask for a top-up.
  """
  use ZahlungsWeb, :live_view

  alias Zahlungs.TopupAccounts

  @impl true
  def mount(_params, _session, socket) do
    {:ok, socket |> assign(page_title: "Rekening tujuan", form_key: 0) |> new_form() |> load()}
  end

  @impl true
  def handle_event("save", %{"account" => params}, socket) do
    user = socket.assigns.current_user
    editing = socket.assigns.editing

    result =
      if editing,
        do: TopupAccounts.update(user, editing, params),
        else: TopupAccounts.create(user, params)

    case result do
      {:ok, _account} ->
        message = if editing, do: "Rekening tujuan diubah.", else: "Rekening tujuan ditambahkan."
        {:noreply, socket |> put_flash(:info, message) |> new_form() |> load()}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, values: params, errors: changeset.errors)}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, error_message(reason)) |> load()}
    end
  end

  def handle_event("edit", %{"id" => id}, socket) do
    case Enum.find(TopupAccounts.list(), &(to_string(&1.id) == to_string(id))) do
      nil ->
        {:noreply, socket |> put_flash(:error, error_message(:not_found)) |> load()}

      account ->
        values = %{
          "bank_name" => account.bank_name,
          "account_number" => account.account_number,
          "account_holder" => account.account_holder
        }

        {:noreply, socket |> new_form() |> assign(editing: account.id, values: values)}
    end
  end

  def handle_event("cancel_edit", _params, socket), do: {:noreply, new_form(socket)}

  def handle_event("set_active", %{"id" => id, "active" => active}, socket) do
    active? = to_string(active) == "true"

    socket =
      case TopupAccounts.set_active(socket.assigns.current_user, id, active?) do
        {:ok, %{active: true}} -> put_flash(socket, :info, "Rekening diaktifkan.")
        {:ok, _account} -> put_flash(socket, :info, "Rekening dinonaktifkan.")
        {:error, reason} -> put_flash(socket, :error, error_message(reason))
      end

    {:noreply, load(socket)}
  end

  # An empty form with new ids: the browser keeps what is in a focused field
  # of a form that stays.
  defp new_form(socket) do
    socket
    |> update(:form_key, &(&1 + 1))
    |> assign(editing: nil, values: %{}, errors: [])
  end

  defp load(socket) do
    accounts = TopupAccounts.list()
    assign(socket, accounts: accounts, open?: Enum.any?(accounts, & &1.active))
  end

  defp error_message(:not_platform_admin), do: "Hanya pengelola yang bisa mengubah rekening ini."
  defp error_message(:not_found), do: "Rekening tidak ditemukan."

  @impl true
  def render(assigns) do
    ~H"""
    <div class="md3 -m-6 rounded-xl bg-surface p-4 text-on-surface sm:p-6">
      <.md_button variant="text" navigate={~p"/platform/balances"} class="-ml-3">
        <:icon><.md_icon name="arrow_back" class="size-5" /></:icon>
        Saldo usaha
      </.md_button>
      <h1 class="mt-2 text-title-lg">Rekening tujuan</h1>
      <p class="mt-1 max-w-xl text-body-md text-on-surface-variant">
        Semua usaha mentransfer ke salah satu rekening ini untuk mengisi saldo layanan. Tanpa rekening aktif, pengajuan baru tertutup.
      </p>
      <p
        :if={not @open?}
        class="mt-3 max-w-xl rounded-md3-md bg-warning-container px-4 py-2 text-body-md text-on-warning-container"
      >
        Pengajuan isi saldo tertutup: belum ada rekening aktif.
      </p>

      <form id={"topup-account-#{@form_key}"} phx-submit="save" class="mt-6 max-w-xl space-y-3">
        <h2 class="text-title-md">{if @editing, do: "Ubah rekening", else: "Tambah rekening"}</h2>
        <.md_text_field
          id={"bank-name-#{@form_key}"}
          name="account[bank_name]"
          value={@values["bank_name"]}
          label="Nama bank"
          maxlength="50"
          autocomplete="off"
          errors={translate_errors(@errors, :bank_name)}
        />
        <.md_text_field
          id={"account-number-#{@form_key}"}
          name="account[account_number]"
          value={@values["account_number"]}
          label="Nomor rekening"
          inputmode="numeric"
          autocomplete="off"
          errors={translate_errors(@errors, :account_number)}
        />
        <.md_text_field
          id={"account-holder-#{@form_key}"}
          name="account[account_holder]"
          value={@values["account_holder"]}
          label="Atas nama"
          maxlength="100"
          autocomplete="off"
          errors={translate_errors(@errors, :account_holder)}
        />
        <div class="flex gap-2">
          <.md_button type="submit" phx-disable-with="Menyimpan...">Simpan</.md_button>
          <.md_button :if={@editing} variant="text" type="button" phx-click="cancel_edit">
            Batal
          </.md_button>
        </div>
      </form>

      <section :if={@accounts != []} class="max-w-xl">
        <h2 class="mt-6 text-title-md">Daftar rekening</h2>
        <ul
          id="topup-accounts"
          class="mt-2 divide-y divide-outline-variant rounded-md3-lg bg-surface-container-lowest"
        >
          <li :for={account <- @accounts} id={"account-#{account.id}"} class="px-4 py-3">
            <div class="flex items-start justify-between gap-3">
              <div class="min-w-0">
                <p class="break-words text-title-sm">{account.bank_name}</p>
                <p class="text-body-lg tabular-nums">{account.account_number}</p>
                <p class="break-words text-body-sm text-on-surface-variant">
                  a.n. {account.account_holder}
                </p>
              </div>
              <.md_badge tone={if account.active, do: "success", else: "neutral"}>
                {if account.active, do: "Aktif", else: "Nonaktif"}
              </.md_badge>
            </div>
            <div class="-ml-3 mt-1 flex flex-wrap">
              <.md_button variant="text" type="button" phx-click="edit" phx-value-id={account.id}>
                Ubah
              </.md_button>
              <.md_button
                variant="text"
                type="button"
                phx-click="set_active"
                phx-value-id={account.id}
                phx-value-active={to_string(not account.active)}
              >
                {if account.active, do: "Nonaktifkan", else: "Aktifkan"}
              </.md_button>
            </div>
          </li>
        </ul>
      </section>
    </div>
    """
  end
end
