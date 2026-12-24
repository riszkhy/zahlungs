defmodule ZahlungsWeb.PlatformLive.CentralAccount do
  @moduledoc """
  The platform operator's "Akun SBI": the provider account for every
  organization (`Zahlungs.CentralServices`). Secret credentials are write-only:
  they are neither shown back nor kept in the assigns.

  Shows the operator's balance there as last checked
  (`Zahlungs.CentralServices.ProviderBalance`); the page itself asks the
  provider only by "Cek sekarang". "Ubah" sets the limit in a popup, `limiting`:
  nil, or what was typed with its error.
  """
  use ZahlungsWeb, :live_view

  alias Zahlungs.{CentralServices, Deposits, LocalTime, ServiceWallets}
  alias Zahlungs.CentralServices.ProviderBalance
  alias Zahlungs.Services.Provider
  alias ZahlungsWeb.{AmountInput, WalletLevel}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: ProviderBalance.subscribe()
    {:ok, account} = CentralServices.get_account(socket.assigns.current_user)

    {:ok,
     socket
     |> assign(page_title: "Akun SBI", form_key: 0, limiting: nil)
     |> saved(account)
     |> load_balance()}
  end

  defp load_balance(socket) do
    {:ok, status} = ProviderBalance.status(socket.assigns.current_user)
    {:ok, spendable} = ServiceWallets.spendable(socket.assigns.current_user)
    assign(socket, status: status, spendable: spendable)
  end

  # The form as it stands for a saved (or no) account, with new ids: the
  # browser keeps what was typed in a secret field that stays.
  defp saved(socket, account) do
    socket
    |> update(:form_key, &(&1 + 1))
    |> assign(
      account: account,
      provider: if(account, do: account.provider, else: default_provider()),
      public: if(account, do: CentralServices.public_values(account), else: %{}),
      errors: []
    )
  end

  defp default_provider, do: "sbi"

  @impl true
  def handle_event("change", %{"account" => params}, socket),
    do: {:noreply, typed(socket, params)}

  def handle_event("save", %{"account" => params}, socket) do
    case CentralServices.save_account(socket.assigns.current_user, params) do
      {:ok, account} ->
        {:noreply,
         socket
         |> saved(account)
         |> load_balance()
         |> put_flash(:info, "Akun SBI disimpan.")}

      {:error, %Ecto.Changeset{errors: errors}} ->
        {:noreply, socket |> typed(params) |> assign(:errors, errors)}

      {:error, :not_platform_admin} ->
        {:noreply, put_flash(socket, :error, "Hanya pengelola yang bisa mengubah akun ini.")}
    end
  end

  def handle_event("check", _params, socket) do
    case ProviderBalance.check(socket.assigns.current_user) do
      :ok -> {:noreply, load_balance(socket)}
      {:error, reason} -> {:noreply, put_flash(socket, :error, refused(reason))}
    end
  end

  def handle_event("open_limit", _params, %{assigns: %{status: %{limit: limit}}} = socket),
    do: {:noreply, assign(socket, :limiting, %{value: AmountInput.show_whole(limit), error: nil})}

  def handle_event("close_limit", _params, socket),
    do: {:noreply, assign(socket, :limiting, nil)}

  def handle_event("save_limit", params, %{assigns: %{limiting: %{}}} = socket) do
    typed = if is_binary(params["limit"]), do: params["limit"], else: ""

    with {:ok, amount} <- AmountInput.strict(typed),
         {:ok, _account} <- ProviderBalance.set_limit(socket.assigns.current_user, amount) do
      {:noreply,
       socket
       |> assign(:limiting, nil)
       |> put_flash(:info, "Batas pengingat disimpan.")
       |> load_balance()}
    else
      {:error, reason} ->
        {:noreply, assign(socket, :limiting, %{value: typed, error: refused(reason)})}
    end
  end

  def handle_event(event, _params, socket) when event in ["open_limit", "save_limit"],
    do: {:noreply, socket}

  defp refused(message) when is_binary(message), do: message
  defp refused(:no_account), do: "Isi akun SBI dulu."
  defp refused(:not_platform_admin), do: "Hanya pengelola yang bisa melakukan ini."
  defp refused(%Ecto.Changeset{errors: [{_field, {message, _opts}} | _]}), do: message

  @impl true
  def handle_info(:provider_balance_changed, socket), do: {:noreply, load_balance(socket)}

  # Keeps what isn't secret; the browser keeps the rest.
  defp typed(socket, params) do
    provider = params["provider"] || socket.assigns.provider
    public = for {key, _label, :text} <- Deposits.credential_fields(provider), do: key

    assign(socket,
      provider: provider,
      public: Map.take(params["credentials"] || %{}, public),
      errors: []
    )
  end

  defp stored?(account, provider), do: account != nil and account.provider == provider

  defp time(at), do: at |> LocalTime.to_local() |> Calendar.strftime("%d %b %Y %H:%M")

  @impl true
  def render(assigns) do
    ~H"""
    <div class="md3 -m-6 rounded-xl bg-surface p-4 text-on-surface sm:p-6">
      <.md_button variant="text" navigate={~p"/platform/services"} class="-ml-3">
        <:icon><.md_icon name="arrow_back" class="size-5" /></:icon>
        Layanan pusat
      </.md_button>
      <h1 class="mt-2 text-title-lg">Akun SBI</h1>
      <p class="mt-1 max-w-xl text-body-md text-on-surface-variant">
        Satu akun untuk semua usaha yang memakai layanan pusat.
      </p>

      <form
        id={"central-account-#{@form_key}"}
        phx-change="change"
        phx-submit="save"
        class="mt-4 max-w-xl space-y-3"
      >
        <.md_text_field
          :if={length(Provider.options()) > 1}
          id="central-provider"
          type="select"
          name="account[provider]"
          label="Penyedia"
          options={Provider.options()}
          value={@provider}
          errors={translate_errors(@errors, :provider)}
        />
        <input :if={length(Provider.options()) <= 1} type="hidden" name="account[provider]" value={@provider} />

        <%= for {key, label, kind} <- Deposits.credential_fields(@provider) do %>
          <.md_text_field
            :if={kind == :text}
            id={"credential-#{@provider}-#{key}-#{@form_key}"}
            name={"account[credentials][#{key}]"}
            value={@public[key]}
            label={label}
            autocomplete="off"
          />
          <%!-- The browser keeps what is typed: a re-render would empty it. --%>
          <.md_text_field
            :if={kind == :secret}
            id={"credential-#{@provider}-#{key}-#{@form_key}"}
            type="password"
            name={"account[credentials][#{key}]"}
            value=""
            label={label}
            supporting={
              if stored?(@account, @provider), do: "tersimpan, kosongkan bila tidak diganti"
            }
            autocomplete="new-password"
            phx-update="ignore"
          />
        <% end %>
        <p
          :for={message <- translate_errors(@errors, :credentials)}
          role="alert"
          class="text-body-sm text-error"
        >
          {message}
        </p>
        <.md_button type="submit" phx-disable-with="Menyimpan...">Simpan</.md_button>
      </form>

      <section :if={@status} class="mt-6 max-w-xl rounded-md3-lg bg-surface-container-high p-4">
        <div class="flex flex-wrap items-start justify-between gap-3">
          <div id="provider-balance" role="status">
            <h2 class="text-title-sm text-on-surface-variant">Saldo SBI</h2>
            <p
              :if={@status.balance}
              class={[
                "mt-1 flex flex-wrap items-center gap-2 text-headline-sm tabular-nums",
                Decimal.negative?(@status.balance) && "text-error"
              ]}
            >
              {format_price(@status.balance)}
              <WalletLevel.badge level={@status.level} />
            </p>
            <p class="mt-1 text-body-md text-on-surface-variant">
              {if @status.checked_at, do: "Dicek #{time(@status.checked_at)}", else: "Belum dicek."}
            </p>
            <div :if={@status.error} class="mt-2 text-body-md text-error">
              <p>Pengecekan terakhir gagal: {@status.error}</p>
              <p>Periksa kredensial dan alamat IP server di SBI.</p>
            </div>
          </div>
          <.md_button
            variant="outlined"
            type="button"
            phx-click="check"
            phx-disable-with="Menghubungi SBI..."
          >
            Cek sekarang
          </.md_button>
        </div>
        <p class="mt-2 flex flex-wrap items-center text-body-md text-on-surface-variant">
          {WalletLevel.limit_text(@status.limit)}
          <.md_button variant="text" type="button" phx-click="open_limit">Ubah</.md_button>
        </p>
        <div class="mt-2 border-t border-outline-variant pt-3">
          <p class="flex flex-wrap justify-between gap-x-4 text-body-md">
            <span>Saldo usaha yang bisa terpakai</span>
            <span class="tabular-nums">{format_price(@spendable)}</span>
          </p>
          <p class="mt-1 text-body-sm text-on-surface-variant">
            Jumlah saldo semua usaha aktif di layanan pusat. Bila lebih besar dari saldo SBI, saldo SBI bisa habis lebih dulu.
          </p>
        </div>
      </section>

      <WalletLevel.limit_dialog :if={@limiting} limiting={@limiting} />
    </div>
    """
  end
end
