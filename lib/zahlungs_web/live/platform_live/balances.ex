defmodule ZahlungsWeb.PlatformLive.Balances do
  @moduledoc """
  The platform operator's "Saldo usaha" pages: every organization's prepaid
  service balance (`:index`), and one organization's (`:show`) with its
  entries, "Tambah saldo" and "Koreksi".

  Both go through a popup of two steps, the form and then a confirmation with
  the balance before and after. Its state is one assign, `popup`: nil, or a map
  with its `step` (`:form` or `:review`). Only a popup in review can be
  confirmed, and confirming closes it, so a second click records nothing. A
  confirmation right after the review appears (`:confirm_pause_ms`) is the
  second click of a double click on "Lanjut", and does nothing either.

  An organization's page also switches whose services it sells
  (`CentralServices.set_source/3`), after a popup: `switching` is the source
  asked for, or nil.

  Top-up requests (`Zahlungs.TopupRequests`) are on both pages: the waiting ones
  of every organization on the list, all of its own on an organization's page.
  Deciding on one is `ZahlungsWeb.TopupReview`'s popup.
  """
  use ZahlungsWeb, :live_view

  import ZahlungsWeb.ServiceWalletEntries, only: [assign_page: 3, entries: 1, signed: 1]

  import ZahlungsWeb.TopupRequestList, only: [assign_requests: 3, requests: 1]

  alias Zahlungs.{CentralServices, ServiceWallets, TopupAccounts, TopupRequests}
  alias Zahlungs.Deposits.Desk
  alias ZahlungsWeb.{AmountInput, TopupRequestList, TopupReview, WalletLevel}

  @kinds ~w(topup correction)
  @review_events TopupReview.events()

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: TopupRequests.subscribe(:all)

    {:ok,
     assign(socket,
       page_title: "Saldo usaha",
       search: "",
       low_only?: false,
       popup: nil,
       checking: nil
     )}
  end

  @impl true
  def handle_params(params, _url, socket) do
    # In the address, so topping one up and coming back keeps the filter.
    socket = assign(socket, :low_only?, params["perlu_diisi"] == "1")
    {:noreply, apply_action(socket, socket.assigns.live_action, params)}
  end

  defp list_path(true = _low_only?), do: ~p"/platform/balances?perlu_diisi=1"
  defp list_path(false), do: ~p"/platform/balances"

  defp show_path(organization, true = _low_only?),
    do: ~p"/platform/balances/#{organization.id}?perlu_diisi=1"

  defp show_path(organization, false), do: ~p"/platform/balances/#{organization.id}"

  defp apply_action(socket, :index, _params) do
    socket
    |> assign(:account?, TopupAccounts.any_active?())
    |> load_list()
    |> load_requests()
  end

  defp apply_action(socket, :show, %{"id" => id}) do
    case ServiceWallets.get_organization(socket.assigns.current_user, id) do
      {:ok, organization} ->
        if connected?(socket), do: ServiceWallets.subscribe(organization.id)

        socket
        |> assign(
          popup: nil,
          checking: nil,
          switching: nil,
          stopping: [],
          organization: organization
        )
        |> assign(page: 1, requests_page: 1)
        |> load()

      {:error, _reason} ->
        not_found(socket)
    end
  end

  @impl true
  def handle_event("search", %{"q" => search}, socket),
    do: {:noreply, socket |> assign(:search, search) |> load_list()}

  def handle_event("toggle_low", _params, socket),
    do: {:noreply, push_patch(socket, to: list_path(not socket.assigns.low_only?))}

  def handle_event("page", %{"to" => to}, socket),
    do: {:noreply, assign_page(socket, socket.assigns.organization.id, to)}

  def handle_event("requests_page", %{"to" => to}, socket),
    do: {:noreply, assign_requests(socket, socket.assigns.organization.id, to)}

  def handle_event(event, params, socket) when event in @review_events do
    socket = TopupReview.handle(event, params, socket)
    if event == "check_request", do: follow_balance(socket)
    # A decision, or finding one made elsewhere, closes the popup.
    {:noreply, if(socket.assigns.checking, do: socket, else: reload(socket))}
  end

  def handle_event("ask_source", %{"to" => "central"}, socket),
    do: {:noreply, assign(socket, :switching, "central")}

  # Going back stops the services of a store without an account: named first.
  def handle_event("ask_source", %{"to" => "own"}, socket) do
    %{current_user: operator, organization: organization} = socket.assigns

    case Desk.stores_without_account(operator, organization.id) do
      {:ok, stores} ->
        {:noreply, assign(socket, switching: "own", stopping: Enum.map(stores, & &1.name))}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("cancel_source", _params, socket),
    do: {:noreply, assign(socket, :switching, nil)}

  def handle_event("confirm_source", _params, %{assigns: %{switching: nil}} = socket),
    do: {:noreply, socket}

  def handle_event("confirm_source", _params, socket) do
    %{current_user: operator, organization: organization, switching: source} = socket.assigns
    result = CentralServices.set_source(operator, organization.id, source)
    {:noreply, socket |> assign(:switching, nil) |> source_flash(result) |> load()}
  end

  def handle_event("open", %{"kind" => kind}, socket) when kind in @kinds do
    if kind == "topup" and not active?(socket.assigns.organization) do
      {:noreply, put_flash(socket, :error, error_message(:not_active))}
    else
      params = %{"direction" => "add", "amount" => "", "note" => ""}
      {:noreply, assign(socket, :popup, form_step(kind, params))}
    end
  end

  # Keeps the chosen direction marked while the form is filled in.
  def handle_event("change", %{"entry" => params}, %{assigns: %{popup: %{step: :form}}} = socket),
    do: {:noreply, update(socket, :popup, &%{&1 | params: params})}

  def handle_event("review", %{"entry" => params}, %{assigns: %{popup: %{step: :form}}} = socket) do
    kind = socket.assigns.popup.kind
    {:noreply, assign(socket, :popup, review(kind, params))}
  end

  def handle_event("back", _params, %{assigns: %{popup: %{step: :review} = popup}} = socket),
    do: {:noreply, assign(socket, :popup, form_step(popup.kind, popup.params))}

  # Only the step on screen is cancelled: the other one's dialog, still fading
  # out, takes a click as one outside it.
  def handle_event("cancel", %{"step" => step}, socket) do
    popup = socket.assigns.popup

    if popup && to_string(popup.step) == step,
      do: {:noreply, assign(socket, :popup, nil)},
      else: {:noreply, socket}
  end

  def handle_event("confirm", _params, %{assigns: %{popup: %{step: :review} = popup}} = socket) do
    if now_ms() - popup.shown_at < Application.get_env(:zahlungs, :confirm_pause_ms, 500),
      do: {:noreply, socket},
      else: confirm(socket, popup)
  end

  # An event for a popup that is closed, or on its other step.
  def handle_event(event, _params, socket) when event in ~w(change review back confirm),
    do: {:noreply, socket}

  # Also with the popup open: its before and after follow the balance.
  @impl true
  def handle_info({:service_wallet_changed, _organization_id}, socket),
    do: {:noreply, socket |> TopupReview.refresh() |> reload()}

  def handle_info({:topup_requests_changed, _organization_id}, socket),
    do: {:noreply, socket |> TopupReview.refresh() |> load_requests()}

  defp reload(%{assigns: %{live_action: :index}} = socket),
    do: socket |> load_list() |> load_requests()

  defp reload(socket), do: load(socket)

  defp load_requests(%{assigns: %{live_action: :index}} = socket) do
    {:ok, pending} = TopupRequests.list_pending(socket.assigns.current_user)
    assign(socket, pending: pending, page_title: page_title(length(pending)))
  end

  defp load_requests(socket),
    do: assign_requests(socket, socket.assigns.organization.id, socket.assigns.requests_page)

  # The count leads the tab's title, so it shows while another tab is in front.
  defp page_title(0), do: "Saldo usaha"
  defp page_title(waiting), do: "(#{waiting}) Saldo usaha"

  # The list listens to no balance until a request's popup shows one; an
  # organization's page already does.
  defp follow_balance(%{assigns: %{live_action: :index, checking: %{request: request}}} = socket) do
    if connected?(socket) do
      ServiceWallets.unsubscribe(request.organization_id)
      ServiceWallets.subscribe(request.organization_id)
    end
  end

  defp follow_balance(_socket), do: :ok

  defp confirm(socket, popup) do
    attrs = %{"amount" => popup.amount, "note" => popup.note}
    result = record(popup.kind, socket.assigns.current_user, socket.assigns.organization, attrs)
    socket = assign(socket, :popup, nil)

    case result do
      {:ok, entry} ->
        {:noreply,
         socket
         |> put_flash(:info, done_message(entry, socket.assigns.organization))
         |> assign(:page, 1)
         |> load()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, error_message(reason)) |> load()}
    end
  end

  defp load_list(socket) do
    %{current_user: operator, search: search, low_only?: low_only?} = socket.assigns
    {:ok, rows} = ServiceWallets.list_wallets(operator, search: search, low_only: low_only?)
    {:ok, low_count} = ServiceWallets.count_low(operator)
    assign(socket, rows: rows, low_count: low_count)
  end

  defp load(socket) do
    id = socket.assigns.organization.id

    case ServiceWallets.get_organization(socket.assigns.current_user, id) do
      {:ok, organization} ->
        balance = ServiceWallets.balance(id)
        {:ok, accounts} = Desk.count_accounts(socket.assigns.current_user, id)

        socket
        |> assign(:deposit_accounts, accounts)
        |> assign(organization: organization, balance: balance)
        |> assign(:level, ServiceWallets.level(organization, balance))
        |> assign_page(id, socket.assigns.page)
        |> load_requests()

      {:error, _reason} ->
        not_found(socket)
    end
  end

  defp not_found(socket) do
    socket
    |> put_flash(:error, error_message(:not_found))
    |> push_navigate(to: ~p"/platform/balances")
  end

  defp source_flash(socket, {:ok, organization}) do
    put_flash(
      socket,
      :info,
      "#{organization.name} sekarang memakai #{source_label(organization)}."
    )
  end

  defp source_flash(socket, {:error, reason}),
    do: put_flash(socket, :error, error_message(reason))

  defp source_label(%{service_source: "central"}), do: "layanan pusat"
  defp source_label(_own), do: "akun sendiri"

  ## The popup

  defp form_step(kind, params, errors \\ %{}),
    do: %{step: :form, kind: kind, params: params, errors: errors}

  # The review step when what was typed is right, else the form with its errors.
  defp review(kind, params) do
    case AmountInput.strict(params["amount"]) do
      {:ok, plain} ->
        amount = if subtract?(kind, params) and plain != "", do: "-" <> plain, else: plain
        review(kind, params, change(kind, amount, params))

      {:error, message} ->
        errors = kind |> change("", params) |> errors()
        form_step(kind, params, %{errors | amount: [message]})
    end
  end

  defp review(kind, params, %{valid?: true} = changeset) do
    %{
      step: :review,
      kind: kind,
      params: params,
      shown_at: now_ms(),
      amount: Ecto.Changeset.get_field(changeset, :amount),
      note: Ecto.Changeset.get_field(changeset, :note)
    }
  end

  defp review(kind, params, changeset), do: form_step(kind, params, errors(changeset))

  defp change(kind, amount, params),
    do: ServiceWallets.change_entry(kind, %{"amount" => amount, "note" => params["note"]})

  defp now_ms, do: System.monotonic_time(:millisecond)

  defp subtract?(kind, params), do: kind == "correction" and params["direction"] == "subtract"

  defp errors(changeset) do
    %{
      amount: translate_errors(changeset.errors, :amount),
      note: translate_errors(changeset.errors, :note)
    }
  end

  defp record("topup", operator, organization, attrs),
    do: ServiceWallets.top_up(operator, organization.id, attrs)

  defp record("correction", operator, organization, attrs),
    do: ServiceWallets.correct(operator, organization.id, attrs)

  defp done_message(%{kind: "topup"} = entry, organization),
    do: "Saldo #{organization.name} ditambah #{format_price(entry.amount)}."

  defp done_message(entry, organization),
    do: "Saldo #{organization.name} dikoreksi #{signed(entry.amount)}."

  defp error_message(:not_active), do: "Usaha ini tidak aktif, saldonya tidak bisa ditambah."
  defp error_message(:no_account), do: "Isi akun SBI pusat dulu di menu Layanan pusat."
  defp error_message(:not_found), do: "Usaha tidak ditemukan."
  defp error_message(:not_platform_admin), do: "Hanya pengelola yang bisa mengubah saldo."
  defp error_message(%Ecto.Changeset{}), do: "Belum dicatat. Periksa jumlah dan catatannya."

  defp active?(organization), do: organization.status == "active"

  defp status_label("pending"), do: "Menunggu"
  defp status_label("active"), do: "Aktif"
  defp status_label("suspended"), do: "Ditangguhkan"
  defp status_label("rejected"), do: "Ditolak"

  defp status_tone("active"), do: "success"
  defp status_tone("pending"), do: "warning"
  defp status_tone("suspended"), do: "error"
  defp status_tone(_rejected), do: "neutral"

  defp empty_text(true = _low_only?, ""), do: "Tidak ada usaha yang perlu diisi."
  defp empty_text(true, _search), do: "Tidak ada usaha dengan nama itu yang perlu diisi."
  defp empty_text(false, ""), do: "Belum ada usaha aktif."
  defp empty_text(false, _search), do: "Tidak ada usaha dengan nama itu."

  @impl true
  def render(%{live_action: :index} = assigns) do
    ~H"""
    <div class="md3 -m-6 rounded-xl bg-surface p-4 text-on-surface sm:p-6">
      <div class="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h1 class="text-title-lg">Saldo usaha</h1>
          <p class="mt-1 text-body-md text-on-surface-variant">
            Saldo layanan yang dibayar di muka oleh setiap usaha.
          </p>
        </div>
        <.md_button variant="outlined" navigate={~p"/platform/balances/account"}>
          Rekening tujuan
        </.md_button>
      </div>
      <p :if={not @account?} class="mt-2 text-body-md text-on-surface-variant">
        Belum ada rekening tujuan, jadi usaha belum bisa mengajukan isi saldo.
      </p>

      <section :if={@pending != []} id="pending-requests" class="mt-4">
        <h2 class="text-title-md">Pengajuan ({length(@pending)})</h2>
        <ul class="mt-2 divide-y divide-outline-variant rounded-md3-lg bg-surface-container-lowest">
          <li
            :for={request <- @pending}
            id={"request-#{request.id}"}
            class="flex items-center gap-3 px-4 py-3"
          >
            <span class="min-w-0 flex-1">
              <span class="block break-words text-title-sm">{request.organization.name}</span>
              <span class="block text-body-sm text-on-surface-variant">
                {TopupRequestList.time(request.inserted_at)}
              </span>
            </span>
            <span class="shrink-0 text-title-sm tabular-nums">{format_price(request.amount)}</span>
            <.md_button
              variant="tonal"
              type="button"
              phx-click="check_request"
              phx-value-id={request.id}
            >
              Periksa
            </.md_button>
          </li>
        </ul>
      </section>
      <TopupReview.dialog :if={@checking} checking={@checking} />

      <form id="wallet-search" phx-change="search" phx-submit="search" class="mt-4 max-w-xl">
        <.md_search
          id="wallet-search-q"
          name="q"
          value={@search}
          placeholder="Cari usaha..."
          aria-label="Cari usaha"
          autocomplete="off"
          phx-debounce="300"
        />
      </form>

      <.md_chip
        :if={@low_count > 0 or @low_only?}
        class="mt-3"
        selected={@low_only?}
        phx-click="toggle_low"
      >
        Perlu diisi ({@low_count})
      </.md_chip>

      <p :if={@rows == []} class="mt-6 text-body-md text-on-surface-variant">
        {empty_text(@low_only?, String.trim(@search))}
      </p>
      <ul
        :if={@rows != []}
        id="wallets"
        class="mt-4 divide-y divide-outline-variant rounded-md3-lg bg-surface-container-lowest"
      >
        <li :for={row <- @rows} id={"wallet-#{row.organization.id}"}>
          <.link
            navigate={show_path(row.organization, @low_only?)}
            class="md-state flex min-h-[56px] items-center gap-3 px-4 py-3"
          >
            <span class="min-w-0 flex-1 break-words text-title-sm">{row.organization.name}</span>
            <WalletLevel.badge level={row.level} />
            <.md_badge :if={is_nil(row.level)} tone={status_tone(row.organization.status)}>
              {status_label(row.organization.status)}
            </.md_badge>
            <span class={[
              "shrink-0 text-right text-title-sm tabular-nums sm:w-40",
              Decimal.negative?(row.balance) && "text-error"
            ]}>
              {format_price(row.balance)}
            </span>
          </.link>
        </li>
      </ul>
    </div>
    """
  end

  def render(%{live_action: :show} = assigns) do
    ~H"""
    <div class="md3 -m-6 rounded-xl bg-surface p-4 text-on-surface sm:p-6">
      <.md_button variant="text" navigate={list_path(@low_only?)} class="-ml-3">
        <:icon><.md_icon name="arrow_back" class="size-5" /></:icon>
        Saldo usaha
      </.md_button>

      <div class="mt-2 flex flex-wrap items-end justify-between gap-4">
        <div class="min-w-0">
          <h1 class="break-words text-title-lg">
            {@organization.name}
            <.md_badge tone={status_tone(@organization.status)}>
              {status_label(@organization.status)}
            </.md_badge>
          </h1>
          <p
            id="wallet-balance"
            class={["mt-1 text-headline-sm tabular-nums", Decimal.negative?(@balance) && "text-error"]}
          >
            {format_price(@balance)}
          </p>
          <p
            :if={@organization.service_source == "central"}
            id="low-limit"
            class="mt-1 text-body-md text-on-surface-variant"
          >
            <WalletLevel.badge level={@level} />
            Diingatkan di bawah {format_price(@organization.low_balance_limit)}
          </p>
          <p id="service-source" class="mt-1 text-body-md text-on-surface-variant">
            Layanan: {source_label(@organization)}
            <.md_button
              variant="text"
              type="button"
              phx-click="ask_source"
              phx-value-to={other_source(@organization)}
            >
              {source_action(other_source(@organization))}
            </.md_button>
          </p>
          <p
            :if={@deposit_accounts > 0}
            id="deposit-accounts"
            class="mt-1 text-body-md text-on-surface-variant"
          >
            Akun deposit sendiri: {@deposit_accounts} akun
            <.md_button variant="text" navigate={~p"/platform/balances/#{@organization.id}/deposits"}>
              Atur
            </.md_button>
          </p>
        </div>
        <div class="flex flex-wrap gap-2">
          <.md_button :if={active?(@organization)} type="button" phx-click="open" phx-value-kind="topup">
            Tambah saldo
          </.md_button>
          <.md_button variant="outlined" type="button" phx-click="open" phx-value-kind="correction">
            Koreksi
          </.md_button>
        </div>
      </div>

      <section :if={@requests_total > 0}>
        <h2 class="mt-6 text-title-md">Pengajuan</h2>
        <.requests
          requests={@requests}
          page={@requests_page}
          total={@requests_total}
          proof_path={&~p"/platform/balance-requests/#{&1.id}/proof"}
        >
          <:action :let={request}>
            <.md_button
              variant="text"
              type="button"
              phx-click="check_request"
              phx-value-id={request.id}
            >
              Periksa
            </.md_button>
          </:action>
        </.requests>
      </section>
      <TopupReview.dialog :if={@checking} checking={@checking} />

      <h2 class="mt-6 text-title-md">Mutasi</h2>
      <p :if={@total == 0} class="mt-2 text-body-md text-on-surface-variant">Belum ada mutasi.</p>
      <.entries entries={@entries} page={@page} total={@total} show_recorder />

      <.source_dialog
        :if={@switching}
        to={@switching}
        organization={@organization}
        accounts?={@deposit_accounts > 0}
        stopping={@stopping}
      />
      <.form_dialog :if={@popup && @popup.step == :form} popup={@popup} organization={@organization} />
      <.review_dialog
        :if={@popup && @popup.step == :review}
        popup={@popup}
        organization={@organization}
        balance={@balance}
      />
    </div>
    """
  end

  defp other_source(%{service_source: "central"}), do: "own"
  defp other_source(_own), do: "central"

  defp source_action("central"), do: "Pakai layanan pusat"
  defp source_action("own"), do: "Kembali ke akun sendiri"

  attr :to, :string, required: true
  attr :organization, :map, required: true
  attr :accounts?, :boolean, required: true
  attr :stopping, :list, required: true

  defp source_dialog(assigns) do
    ~H"""
    <.md_dialog id="source-dialog" show on_cancel={JS.push("cancel_source")}>
      <:title>{source_action(@to)} untuk {@organization.name}?</:title>
      <div class="mt-4 space-y-3 text-body-md">
        <p :if={@to == "central"}>
          Usaha ini akan menjual produk Anda lewat akun SBI pusat, dan setiap layanan memotong saldo
          usahanya. Adminnya perlu mengatur harga jual dulu.
        </p>
        <p :if={@to == "own" and @accounts?}>
          Usaha ini kembali menjual produknya sendiri lewat akun depositnya sendiri.
        </p>
        <p :if={@to == "own"}>
          Harga jual layanan pusat dan saldo usahanya tetap tersimpan.
        </p>
        <p
          :if={@to == "own" and not @accounts?}
          role="alert"
          class="rounded-md3-md bg-warning-container px-4 py-2 text-on-warning-container"
        >
          Usaha ini tidak punya akun deposit, jadi layanannya berhenti dijual.
        </p>
        <p
          :if={@to == "own" and @accounts? and @stopping != []}
          role="alert"
          class="rounded-md3-md bg-warning-container px-4 py-2 text-on-warning-container [overflow-wrap:anywhere]"
        >
          Layanan berhenti dijual di {Enum.join(@stopping, ", ")}, karena tidak memakai akun deposit
          aktif. Atur dulu di Akun deposit sendiri.
        </p>
        <p>Layanan yang masih diproses tetap diselesaikan lewat akun yang mengirimnya.</p>
        <p
          :if={@to == "central"}
          role="alert"
          class="rounded-md3-md bg-warning-container px-4 py-2 text-on-warning-container"
        >
          Pastikan SBI sudah mengizinkan penjualan ulang lewat satu akun sebelum dipakai usaha
          sungguhan.
        </p>
      </div>
      <:actions>
        <.md_button variant="text" type="button" phx-click="cancel_source">Batal</.md_button>
        <.md_button type="button" phx-click="confirm_source" phx-disable-with="Mengganti...">
          {source_action(@to)}
        </.md_button>
      </:actions>
    </.md_dialog>
    """
  end

  attr :popup, :map, required: true
  attr :organization, :map, required: true

  defp form_dialog(assigns) do
    ~H"""
    <.md_dialog id="wallet-form-dialog" show on_cancel={JS.push("cancel", value: %{step: "form"})}>
      <:title>
        {if @popup.kind == "topup", do: "Tambah saldo", else: "Koreksi saldo"} {@organization.name}
      </:title>
      <form id="wallet-form" phx-change="change" phx-submit="review" class="mt-4 space-y-3">
        <.md_segmented
          :if={@popup.kind == "correction"}
          name="entry[direction]"
          value={@popup.params["direction"]}
          options={[{"add", "Tambah"}, {"subtract", "Kurangi"}]}
        />
        <.md_text_field
          id="wallet-amount"
          name="entry[amount]"
          value={@popup.params["amount"]}
          label="Jumlah (Rp)"
          inputmode="numeric"
          autocomplete="off"
          phx-hook="MoneyInput"
          data-strict
          errors={@popup.errors[:amount] || []}
        />
        <.md_text_field
          id="wallet-note"
          name="entry[note]"
          value={@popup.params["note"]}
          label={if @popup.kind == "topup", do: "Catatan (opsional)", else: "Alasan"}
          maxlength="255"
          autocomplete="off"
          errors={@popup.errors[:note] || []}
        />
      </form>
      <:actions>
        <.md_button variant="text" type="button" phx-click="cancel" phx-value-step="form">Batal</.md_button>
        <.md_button type="submit" form="wallet-form">Lanjut</.md_button>
      </:actions>
    </.md_dialog>
    """
  end

  attr :popup, :map, required: true
  attr :organization, :map, required: true
  attr :balance, :any, required: true

  defp review_dialog(assigns) do
    assigns = assign(assigns, :balance_after, Decimal.add(assigns.balance, assigns.popup.amount))

    ~H"""
    <.md_dialog id="wallet-review-dialog" show on_cancel={JS.push("cancel", value: %{step: "review"})}>
      <:title>
        {if @popup.kind == "topup", do: "Tambah saldo", else: "Koreksi saldo"} {@organization.name}?
      </:title>
      <dl class="mt-4 space-y-2 text-body-lg tabular-nums">
        <div class="flex justify-between gap-4">
          <dt>Jumlah</dt>
          <dd class="text-title-md">{signed(@popup.amount)}</dd>
        </div>
        <div class="flex justify-between gap-4 text-on-surface-variant">
          <dt>Saldo sebelum</dt>
          <dd>{format_price(@balance)}</dd>
        </div>
        <div class="flex justify-between gap-4">
          <dt>Saldo sesudah</dt>
          <dd class={Decimal.negative?(@balance_after) && "text-error"}>{format_price(@balance_after)}</dd>
        </div>
      </dl>
      <p :if={@popup.note} class="mt-3 break-words text-body-md text-on-surface-variant">
        {@popup.note}
      </p>
      <p
        :if={Decimal.negative?(@balance_after)}
        role="alert"
        class="mt-3 rounded-md3-md bg-warning-container px-4 py-2 text-body-md text-on-warning-container"
      >
        Saldo menjadi minus: usaha ini berutang ke pengelola.
      </p>
      <%!-- Batal comes first: the popup focuses it, so a stray Enter records nothing. --%>
      <:actions>
        <.md_button variant="text" type="button" phx-click="cancel" phx-value-step="review">Batal</.md_button>
        <.md_button variant="text" type="button" phx-click="back">Ubah</.md_button>
        <.md_button type="button" phx-click="confirm" phx-disable-with="Mencatat...">
          {if @popup.kind == "topup", do: "Tambah saldo", else: "Catat koreksi"}
        </.md_button>
      </:actions>
    </.md_dialog>
    """
  end
end
