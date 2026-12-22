defmodule ZahlungsWeb.PlatformLive.TopupAccount do
  @moduledoc """
  The platform operator's "Rekening tujuan": the one bank account every
  organization transfers to for its service balance. While it is empty no
  organization can ask for a top-up.
  """
  use ZahlungsWeb, :live_view

  alias Zahlungs.PlatformSettings

  @impl true
  def mount(_params, _session, socket) do
    account = PlatformSettings.topup_account()

    {:ok,
     assign(socket,
       page_title: "Rekening tujuan",
       open?: account != nil,
       values: values(account),
       errors: []
     )}
  end

  @impl true
  def handle_event("save", %{"account" => params}, socket) do
    case PlatformSettings.set_topup_account(socket.assigns.current_user, params) do
      {:ok, account} ->
        {:noreply,
         socket
         |> assign(open?: account != nil, values: values(account), errors: [])
         |> put_flash(:info, saved_message(account))}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, values: params, errors: changeset.errors)}

      {:error, :not_platform_admin} ->
        {:noreply, put_flash(socket, :error, "Hanya pengelola yang bisa mengubah rekening ini.")}
    end
  end

  defp values(nil), do: %{}
  defp values(account), do: Map.new(account, fn {key, value} -> {to_string(key), value} end)

  defp saved_message(nil), do: "Rekening tujuan dikosongkan. Pengajuan isi saldo tertutup."
  defp saved_message(_account), do: "Rekening tujuan disimpan."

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
        Semua usaha mentransfer ke rekening ini untuk mengisi saldo layanan. Kosongkan ketiganya untuk menutup pengajuan baru.
      </p>
      <p
        :if={not @open?}
        class="mt-3 max-w-xl rounded-md3-md bg-warning-container px-4 py-2 text-body-md text-on-warning-container"
      >
        Pengajuan isi saldo tertutup: belum ada rekening tujuan.
      </p>

      <form id="topup-account" phx-submit="save" class="mt-4 max-w-xl space-y-3">
        <.md_text_field
          name="account[bank_name]"
          value={@values["bank_name"]}
          label="Nama bank"
          maxlength="50"
          autocomplete="off"
          errors={translate_errors(@errors, :bank_name)}
        />
        <.md_text_field
          name="account[account_number]"
          value={@values["account_number"]}
          label="Nomor rekening"
          inputmode="numeric"
          autocomplete="off"
          errors={translate_errors(@errors, :account_number)}
        />
        <.md_text_field
          name="account[account_holder]"
          value={@values["account_holder"]}
          label="Atas nama"
          maxlength="100"
          autocomplete="off"
          errors={translate_errors(@errors, :account_holder)}
        />
        <.md_button type="submit" phx-disable-with="Menyimpan...">Simpan</.md_button>
      </form>
    </div>
    """
  end
end
