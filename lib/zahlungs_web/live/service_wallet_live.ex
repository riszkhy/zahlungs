defmodule ZahlungsWeb.ServiceWalletLive do
  @moduledoc """
  "Saldo layanan": the prepaid service balance of the admin's own organization,
  its entries (read only) and its requests to add to it
  (`Zahlungs.TopupRequests`). The organization comes from the signed-in user,
  never from the params. The platform operator decides on the requests
  (`PlatformLive.Balances`).

  "Ajukan isi saldo" opens a popup, `asking`: nil, or what was typed with its
  errors. It keeps showing the `accounts` there were when it opened; with
  several, the admin chooses the one transferred to. Sending closes it, so a second click sends nothing. A photo taken
  out of the upload by a try that failed waits in `pending_proof` for the next.

  Where central services are sold it warns of a low balance, and "Ubah" sets
  the limit in a popup, `limiting`: nil, or what was typed with its error.
  """
  use ZahlungsWeb, :live_view

  import ZahlungsWeb.ServiceWalletEntries, only: [assign_page: 3, entries: 1]
  import ZahlungsWeb.TopupRequestList, only: [assign_requests: 3, requests: 1]

  alias Zahlungs.{Deposits, ServiceWallets, TopupAccounts, TopupRequests}
  alias Zahlungs.TopupRequests.Proofs
  alias ZahlungsWeb.{AmountInput, WalletLevel}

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
     |> assign(page: 1, requests_page: 1, asking: nil, pending_proof: nil, limiting: nil)
     |> assign(:accounts, TopupAccounts.list(active_only: true))
     |> assign(:own_accounts?, Deposits.any_account?())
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
    accounts = TopupAccounts.list(active_only: true)

    cond do
      accounts == [] ->
        {:noreply, closed(socket)}

      # Said before the popup tells anyone to transfer.
      TopupRequests.full?(socket.assigns.organization_id) ->
        {:noreply, put_flash(socket, :error, error_message(:too_many))}

      true ->
        {:noreply, assign(socket, accounts: accounts, asking: asking(%{}))}
    end
  end

  def handle_event("close_request", _params, socket), do: {:noreply, close(socket)}

  # Also what a picked photo sends: it keeps what was typed, and the last try's
  # word on the photo and the account goes.
  def handle_event("change_request", %{"request" => params}, %{assigns: %{asking: %{}}} = socket) do
    errors = Map.drop(socket.assigns.asking.errors, [:proof, :account])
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

  def handle_event("open_limit", _params, socket) do
    limit = AmountInput.show_whole(socket.assigns.wallet.limit)
    {:noreply, assign(socket, :limiting, %{value: limit, error: nil})}
  end

  def handle_event("close_limit", _params, socket),
    do: {:noreply, assign(socket, :limiting, nil)}

  def handle_event("save_limit", params, %{assigns: %{limiting: %{}}} = socket) do
    typed = if is_binary(params["limit"]), do: params["limit"], else: ""

    with {:ok, amount} <- AmountInput.strict(typed),
         {:ok, _} <- ServiceWallets.set_low_limit(socket.assigns.current_user, amount) do
      {:noreply,
       socket |> assign(:limiting, nil) |> put_flash(:info, "Batas pengingat disimpan.") |> load()}
    else
      {:error, reason} ->
        {:noreply, assign(socket, :limiting, %{value: typed, error: limit_error(reason)})}
    end
  end

  def handle_event("save_limit", _params, socket), do: {:noreply, socket}

  defp limit_error(message) when is_binary(message), do: message
  defp limit_error(:not_admin), do: "hanya admin yang bisa mengubahnya"

  defp limit_error(%Ecto.Changeset{errors: [{_field, {message, _opts}} | _]}), do: message

  @impl true
  def handle_info({:service_wallet_changed, _organization_id}, socket),
    do: {:noreply, load(socket)}

  def handle_info({:topup_requests_changed, _organization_id}, socket),
    do: {:noreply, load_requests(socket)}

  defp load(socket) do
    id = socket.assigns.organization_id

    socket
    |> assign(:wallet, ServiceWallets.warning(id))
    |> assign_page(id, socket.assigns.page)
  end

  defp load_requests(socket) do
    id = socket.assigns.organization_id

    socket
    |> assign(:request_waiting?, TopupRequests.pending?(id))
    |> assign_requests(id, socket.assigns.requests_page)
  end

  defp limit_text(limit) do
    if Decimal.positive?(limit),
      do: "Ingatkan bila di bawah #{format_price(limit)}",
      else: "Ingatkan bila saldo habis"
  end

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

  # Only one of those the popup shows; the only one needs no choice.
  defp chosen([account], _params), do: account

  defp chosen(accounts, params),
    do: Enum.find(accounts, &(to_string(&1.id) == params["account_id"]))

  defp submit(socket, params) do
    case AmountInput.strict(params["amount"]) do
      {:ok, amount} ->
        attrs = %{"amount" => amount, "note" => params["note"]}
        account = chosen(socket.assigns.accounts, params)

        socket.assigns.current_user
        |> TopupRequests.submit(attrs, socket.assigns.pending_proof, account)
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

  # The photo itself is fine: it waits for the next try.
  defp submitted({:error, :storage}, socket, params),
    do: assign(socket, :asking, asking(params, %{proof: [error_message(:storage)]}))

  defp submitted({:error, :account_required}, socket, params) do
    errors = %{account: ["Pilih rekening yang Anda transfer."]}
    assign(socket, :asking, asking(params, errors))
  end

  # Sent from elsewhere meanwhile. The money may be on its way: nothing is lost.
  defp submitted({:error, :too_many}, socket, params),
    do: assign(socket, :asking, asking(params, %{base: [error_message(:too_many)]}))

  defp submitted({:error, :no_account}, socket, _params), do: closed(socket)

  defp submitted({:error, reason}, socket, _params),
    do: socket |> close() |> put_flash(:error, error_message(reason)) |> load_requests()

  defp closed(socket),
    do:
      socket |> close() |> assign(:accounts, []) |> put_flash(:error, error_message(:no_account))

  # An uploaded photo was taken by `take_proof/1`: its upload has ended, and
  # LiveView drops the entry by itself. Cancelling it would crash the page.
  defp close(socket) do
    socket.assigns.uploads.proof.entries
    |> Enum.reject(& &1.done?)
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
  defp error_message(:storage), do: "Foto belum bisa disimpan. Coba lagi."
  defp error_message(:not_active), do: "Usaha ini tidak aktif."
  defp error_message(:not_admin), do: "Hanya admin yang bisa mengajukan isi saldo."
  defp error_message(:not_pending), do: "Pengajuan ini sudah diputuskan."
  defp error_message(:not_found), do: "Pengajuan tidak ditemukan."

  defp error_message(:too_many),
    do:
      "Masih ada #{TopupRequests.max_pending()} pengajuan yang menunggu. " <>
        "Tunggu keputusannya atau batalkan salah satu."

  defp usage_text(true = _central?, _own_accounts?),
    do: "Setiap layanan memotong saldo ini sebesar harga usahanya. Kalau gagal, saldo kembali."

  defp usage_text(false, true = _own_accounts?),
    do: "Saldo ini belum dipakai untuk layanan. Layanan masih memotong akun deposit Anda sendiri."

  defp usage_text(false, false),
    do: "Layanan belum diaktifkan untuk usaha Anda. Hubungi pengelola Zahlungs."

  @impl true
  def render(assigns) do
    ~H"""
    <div class="md3 -m-6 rounded-xl bg-surface p-4 text-on-surface sm:p-6">
      <div class="flex flex-wrap items-end justify-between gap-4">
        <div>
          <h1 class="text-title-lg">Saldo layanan</h1>
          <p
            id="wallet-balance"
            class={["mt-1 text-headline-sm tabular-nums", Decimal.negative?(@wallet.balance) && "text-error"]}
          >
            {format_price(@wallet.balance)}
          </p>
        </div>
        <.md_button :if={@accounts != []} type="button" phx-click="open_request">Ajukan isi saldo</.md_button>
      </div>
      <div
        :if={@wallet.level}
        id="low-balance"
        role="status"
        class="mt-3 max-w-xl rounded-md3-md bg-warning-container px-4 py-2 text-body-md text-on-warning-container"
      >
        <p class="font-medium">{WalletLevel.text(@wallet.level, @wallet.balance)}</p>
        <p>
          {if @request_waiting?,
            do: "Pengajuan isi saldo sedang diperiksa.",
            else: "Isi saldo supaya kasir tetap bisa menjual layanan."}
        </p>
      </div>
      <p
        :if={@wallet.central?}
        class="mt-2 flex flex-wrap items-center text-body-md text-on-surface-variant"
      >
        {limit_text(@wallet.limit)}
        <.md_button variant="text" type="button" phx-click="open_limit">Ubah</.md_button>
      </p>
      <p class="mt-3 max-w-xl rounded-md3-md bg-surface-container-highest px-4 py-2 text-body-md text-on-surface-variant">
        {usage_text(@wallet.central?, @own_accounts?)}
      </p>
      <.md_button :if={@own_accounts?} variant="text" navigate={~p"/admin/deposits"} class="-ml-3 mt-1">
        Akun deposit sendiri
      </.md_button>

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

      <.md_dialog
        :if={@limiting}
        id="limit-dialog"
        show
        on_cancel={JS.push("close_limit")}
      >
        <:title>Batas pengingat saldo</:title>
        <form id="limit-form" phx-submit="save_limit" class="mt-4">
          <.md_text_field
            id="limit-amount"
            name="limit"
            value={@limiting.value}
            label="Ingatkan bila di bawah (Rp)"
            supporting="Isi 0 bila hanya perlu diingatkan saat saldo habis. Penjualan tidak ditolak karena batas ini."
            inputmode="numeric"
            autocomplete="off"
            phx-hook="MoneyInput"
            data-strict
            errors={List.wrap(@limiting.error)}
          />
        </form>
        <:actions>
          <.md_button variant="text" type="button" phx-click="close_limit">Batal</.md_button>
          <.md_button type="submit" form="limit-form" phx-disable-with="Menyimpan...">Simpan</.md_button>
        </:actions>
      </.md_dialog>

      <.request_dialog
        :if={@asking}
        asking={@asking}
        accounts={@accounts}
        upload={@uploads.proof}
        kept?={@pending_proof != nil}
      />
    </div>
    """
  end

  attr :asking, :map, required: true
  attr :accounts, :list, required: true
  attr :upload, :any, required: true
  attr :kept?, :boolean, required: true

  defp request_dialog(assigns) do
    ~H"""
    <.md_dialog id="request-dialog" show on_cancel={JS.push("close_request")}>
      <:title>Ajukan isi saldo</:title>
      <form id="request-form" phx-change="change_request" phx-submit="submit_request" class="mt-4 space-y-3">
        <fieldset class="rounded-md3-md bg-surface-container-highest px-4 py-3">
          <legend class="sr-only">Rekening tujuan</legend>
          <p class="text-body-sm text-on-surface-variant">
            {if match?([_], @accounts),
              do: "Transfer dulu ke",
              else: "Transfer dulu ke salah satu, lalu pilih yang Anda transfer"}
          </p>
          <div :for={account <- @accounts} class="mt-1 flex items-center gap-2">
            <label class="flex min-w-0 flex-1 items-center gap-3">
              <input
                :if={not match?([_], @accounts)}
                type="radio"
                id={"request-account-#{account.id}"}
                name="request[account_id]"
                value={account.id}
                checked={@asking.params["account_id"] == to_string(account.id)}
                class="size-5 shrink-0 text-primary focus:ring-primary"
              />
              <span class="min-w-0">
                <span class="block break-words text-title-sm">{account.bank_name}</span>
                <span class="block text-title-md tabular-nums">{account.account_number}</span>
                <span class="block break-words text-body-sm text-on-surface-variant">
                  a.n. {account.account_holder}
                </span>
              </span>
            </label>
            <.md_copy_button value={account.account_number} />
          </div>
          <p
            :for={message <- @asking.errors[:account] || []}
            role="alert"
            class="mt-1 text-body-sm text-error"
          >
            {message}
          </p>
        </fieldset>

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
