defmodule ZahlungsWeb.ServiceWalletLive do
  @moduledoc """
  "Saldo layanan": the prepaid service balance of the admin's own organization,
  its entries (read only) and its requests to add to it
  (`Zahlungs.TopupRequests`). The organization comes from the signed-in user,
  never from the params. The platform operator decides on the requests
  (`PlatformLive.Balances`).

  "Ajukan isi saldo" opens a popup, `asking`: nil, or what was typed with its
  errors. Sending closes it, so a second click sends nothing. A photo taken
  out of the upload by a try that failed waits in `pending_proof` for the next.
  """
  use ZahlungsWeb, :live_view

  import ZahlungsWeb.ServiceWalletEntries, only: [assign_page: 3, entries: 1]
  import ZahlungsWeb.TopupRequestList, only: [assign_requests: 3, requests: 1]

  alias Zahlungs.{PlatformSettings, ServiceWallets, TopupRequests}
  alias Zahlungs.TopupRequests.Proofs
  alias ZahlungsWeb.AmountInput

  @impl true
  def mount(_params, _session, socket) do
    organization_id = socket.assigns.current_scope.user.organization_id

    if connected?(socket) do
      ServiceWallets.subscribe(organization_id)
      TopupRequests.subscribe(organization_id)
    end

    {:ok,
     socket
     |> assign(page_title: "Saldo layanan", organization_id: organization_id)
     |> assign(page: 1, requests_page: 1, asking: nil, pending_proof: nil)
     |> assign(:account, PlatformSettings.topup_account())
     |> allow_upload(:proof,
       accept: ~w(.jpg .jpeg .png .webp),
       max_entries: 1,
       max_file_size: Proofs.max_bytes()
     )
     |> load()
     |> load_requests()}
  end

  @impl true
  def handle_event("page", %{"to" => to}, socket),
    do: {:noreply, assign_page(socket, socket.assigns.organization_id, to)}

  def handle_event("requests_page", %{"to" => to}, socket),
    do: {:noreply, assign_requests(socket, socket.assigns.organization_id, to)}

  def handle_event("open_request", _params, socket) do
    account = PlatformSettings.topup_account()

    cond do
      is_nil(account) ->
        {:noreply, closed(socket)}

      # Said before the popup tells anyone to transfer.
      TopupRequests.full?(socket.assigns.organization_id) ->
        {:noreply, put_flash(socket, :error, error_message(:too_many))}

      true ->
        {:noreply, assign(socket, account: account, asking: asking(%{}))}
    end
  end

  def handle_event("close_request", _params, socket), do: {:noreply, close(socket)}

  # Also what a picked photo sends: it keeps what was typed, and the last try's
  # word on the photo goes.
  def handle_event("change_request", %{"request" => params}, %{assigns: %{asking: %{}}} = socket) do
    errors = Map.delete(socket.assigns.asking.errors, :proof)
    {:noreply, assign(socket, :asking, asking(params, errors))}
  end

  def handle_event("submit_request", %{"request" => params}, %{assigns: %{asking: %{}}} = socket) do
    case take_proof(socket) do
      {:ok, socket} -> {:noreply, submit(socket, params)}
      # A photo that can't be uploaded: its error is shown at the field.
      :error -> {:noreply, assign(socket, :asking, asking(params))}
    end
  end

  def handle_event(event, _params, socket) when event in ~w(change_request submit_request),
    do: {:noreply, socket}

  def handle_event("cancel_request", %{"id" => id}, socket) do
    socket =
      case TopupRequests.cancel(socket.assigns.current_user, id) do
        {:ok, _request} -> put_flash(socket, :info, "Pengajuan dibatalkan.")
        {:error, reason} -> put_flash(socket, :error, error_message(reason))
      end

    {:noreply, load_requests(socket)}
  end

  @impl true
  def handle_info({:service_wallet_changed, _organization_id}, socket),
    do: {:noreply, load(socket)}

  def handle_info({:topup_requests_changed, _organization_id}, socket),
    do: {:noreply, load_requests(socket)}

  defp load(socket) do
    id = socket.assigns.organization_id

    socket
    |> assign(:balance, ServiceWallets.balance(id))
    |> assign_page(id, socket.assigns.page)
  end

  defp load_requests(socket),
    do: assign_requests(socket, socket.assigns.organization_id, socket.assigns.requests_page)

  ## The popup

  defp asking(params, errors \\ %{}), do: %{params: params, errors: errors}

  # A newly picked photo replaces the one that was waiting.
  defp take_proof(socket) do
    case uploaded_entries(socket, :proof) do
      {[], []} ->
        {:ok, socket}

      {_done, []} ->
        [bytes | _] =
          consume_uploaded_entries(socket, :proof, fn %{path: path}, _entry ->
            {:ok, File.read!(path)}
          end)

        {:ok, assign(socket, :pending_proof, bytes)}

      {_done, _in_progress} ->
        :error
    end
  end

  defp submit(socket, params) do
    case AmountInput.strict(params["amount"]) do
      {:ok, amount} ->
        attrs = %{"amount" => amount, "note" => params["note"]}

        socket.assigns.current_user
        |> TopupRequests.submit(attrs, socket.assigns.pending_proof, socket.assigns.account)
        |> submitted(socket, params)

      {:error, message} ->
        assign(socket, :asking, asking(params, %{amount: [message]}))
    end
  end

  defp submitted({:ok, request}, socket, _params) do
    socket
    |> close()
    |> put_flash(
      :info,
      "Pengajuan #{format_price(request.amount)} dikirim. Saldo bertambah setelah disetujui."
    )
    |> assign(:requests_page, 1)
    |> load_requests()
  end

  defp submitted({:error, %Ecto.Changeset{errors: errors}}, socket, params) do
    errors = Map.new([:amount, :note], &{&1, translate_errors(errors, &1)})
    assign(socket, :asking, asking(params, errors))
  end

  defp submitted({:error, reason}, socket, params)
       when reason in [:proof_required, :invalid_image, :too_large] do
    errors = %{proof: [error_message(reason)]}
    assign(socket, asking: asking(params, errors), pending_proof: nil)
  end

  # Sent from elsewhere meanwhile. The money may be on its way: nothing is lost.
  defp submitted({:error, :too_many}, socket, params),
    do: assign(socket, :asking, asking(params, %{base: [error_message(:too_many)]}))

  defp submitted({:error, :no_account}, socket, _params), do: closed(socket)

  defp submitted({:error, reason}, socket, _params),
    do: socket |> close() |> put_flash(:error, error_message(reason)) |> load_requests()

  defp closed(socket),
    do:
      socket |> close() |> assign(:account, nil) |> put_flash(:error, error_message(:no_account))

  defp close(socket) do
    socket.assigns.uploads.proof.entries
    |> Enum.reduce(socket, &cancel_upload(&2, :proof, &1.ref))
    |> assign(asking: nil, pending_proof: nil)
  end

  defp proof_errors(asking, upload) do
    upload_errors =
      upload_errors(upload) ++ Enum.flat_map(upload.entries, &upload_errors(upload, &1))

    Enum.uniq(Map.get(asking.errors, :proof, []) ++ Enum.map(upload_errors, &upload_error/1))
  end

  defp upload_error(:too_large), do: error_message(:too_large)
  defp upload_error(:not_accepted), do: error_message(:invalid_image)
  defp upload_error(:too_many_files), do: "Pilih satu foto saja."
  defp upload_error(_other), do: "Foto tidak bisa diunggah. Coba lagi."

  defp error_message(:no_account), do: "Pengajuan isi saldo sedang ditutup pengelola."
  defp error_message(:proof_required), do: "Pilih foto bukti transfer."
  defp error_message(:invalid_image), do: "Bukti harus foto JPG, PNG atau WebP."
  defp error_message(:too_large), do: "Foto terlalu besar (maks. 2 MB)."
  defp error_message(:not_active), do: "Usaha ini tidak aktif."
  defp error_message(:not_admin), do: "Hanya admin yang bisa mengajukan isi saldo."
  defp error_message(:not_pending), do: "Pengajuan ini sudah diputuskan."
  defp error_message(:not_found), do: "Pengajuan tidak ditemukan."

  defp error_message(:too_many),
    do:
      "Masih ada #{TopupRequests.max_pending()} pengajuan yang menunggu. " <>
        "Tunggu keputusannya atau batalkan salah satu."

  @impl true
  def render(assigns) do
    ~H"""
    <div class="md3 -m-6 rounded-xl bg-surface p-4 text-on-surface sm:p-6">
      <.md_button variant="text" navigate={~p"/admin/deposits"} class="-ml-3">
        <:icon><.md_icon name="arrow_back" class="size-5" /></:icon>
        Deposit
      </.md_button>

      <div class="mt-2 flex flex-wrap items-end justify-between gap-4">
        <div>
          <h1 class="text-title-lg">Saldo layanan</h1>
          <p
            id="wallet-balance"
            class={["mt-1 text-headline-sm tabular-nums", Decimal.negative?(@balance) && "text-error"]}
          >
            {format_price(@balance)}
          </p>
        </div>
        <.md_button :if={@account} type="button" phx-click="open_request">Ajukan isi saldo</.md_button>
      </div>
      <p class="mt-3 max-w-xl rounded-md3-md bg-surface-container-highest px-4 py-2 text-body-md text-on-surface-variant">
        Saldo ini belum dipakai untuk layanan. Layanan masih memotong akun deposit Anda sendiri.
      </p>

      <section :if={@requests_total > 0}>
        <h2 class="mt-6 text-title-md">Pengajuan</h2>
        <.requests
          requests={@requests}
          page={@requests_page}
          total={@requests_total}
          store={@current_scope.store}
          proof_path={&~p"/admin/service-balance/requests/#{&1.id}/proof"}
        >
          <:action :let={request}>
            <.md_button
              variant="text"
              type="button"
              phx-click="cancel_request"
              phx-value-id={request.id}
              data-confirm="Batalkan pengajuan ini?"
            >
              Batalkan
            </.md_button>
          </:action>
        </.requests>
      </section>

      <h2 class="mt-6 text-title-md">Mutasi</h2>
      <p :if={@total == 0} class="mt-2 text-body-md text-on-surface-variant">Belum ada saldo.</p>
      <.entries entries={@entries} page={@page} total={@total} store={@current_scope.store} />

      <.request_dialog
        :if={@asking}
        asking={@asking}
        account={@account}
        upload={@uploads.proof}
        kept?={@pending_proof != nil}
      />
    </div>
    """
  end

  attr :asking, :map, required: true
  attr :account, :map, required: true
  attr :upload, :any, required: true
  attr :kept?, :boolean, required: true

  defp request_dialog(assigns) do
    ~H"""
    <.md_dialog id="request-dialog" show on_cancel={JS.push("close_request")}>
      <:title>Ajukan isi saldo</:title>
      <div class="mt-4 rounded-md3-md bg-surface-container-highest px-4 py-3">
        <p class="text-body-sm text-on-surface-variant">Transfer dulu ke</p>
        <p class="text-title-sm">{@account.bank_name}</p>
        <p class="flex items-center gap-1 text-title-md tabular-nums">
          {@account.account_number} <.md_copy_button value={@account.account_number} />
        </p>
        <p class="text-body-sm text-on-surface-variant">a.n. {@account.account_holder}</p>
      </div>

      <form id="request-form" phx-change="change_request" phx-submit="submit_request" class="mt-4 space-y-3">
        <.md_text_field
          id="request-amount"
          name="request[amount]"
          value={@asking.params["amount"]}
          label="Jumlah yang ditransfer (Rp)"
          inputmode="numeric"
          autocomplete="off"
          phx-hook="MoneyInput"
          data-strict
          errors={@asking.errors[:amount] || []}
        />

        <%!-- Picked on the phone, shrunk by the PhotoResize hook, handed to the upload. --%>
        <div id="request-proof" phx-hook="PhotoResize" data-upload="proof" data-max-side="1600">
          <p class="text-body-sm text-on-surface-variant">Bukti transfer</p>
          <.live_img_preview
            :for={entry <- @upload.entries}
            entry={entry}
            class="mt-1 max-h-48 rounded-md3-xs border border-outline-variant"
          />
          <p :if={@kept? and @upload.entries == []} class="mt-1 text-body-md">
            Foto bukti sudah dipilih.
          </p>
          <label class="md-state mt-1 inline-flex h-10 cursor-pointer items-center rounded-full border border-outline px-6 text-label-lg text-primary focus-within:ring-2 focus-within:ring-primary">
            {if @kept? or @upload.entries != [], do: "Ganti foto", else: "Pilih foto"}
            <input type="file" accept="image/*" data-photo-picker class="sr-only" />
          </label>
          <.live_file_input upload={@upload} class="hidden" />
          <p :for={message <- proof_errors(@asking, @upload)} class="mt-1 text-body-sm text-error">
            {message}
          </p>
        </div>

        <.md_text_field
          id="request-note"
          name="request[note]"
          value={@asking.params["note"]}
          label="Catatan (opsional)"
          maxlength="200"
          autocomplete="off"
          errors={@asking.errors[:note] || []}
        />
        <p
          :for={message <- @asking.errors[:base] || []}
          role="alert"
          class="text-body-md text-error"
        >
          {message}
        </p>
      </form>
      <:actions>
        <.md_button variant="text" type="button" phx-click="close_request">Batal</.md_button>
        <.md_button type="submit" form="request-form" phx-disable-with="Mengirim...">
          Kirim pengajuan
        </.md_button>
      </:actions>
    </.md_dialog>
    """
  end
end
