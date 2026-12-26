defmodule ZahlungsWeb.PlatformLive.Deposits do
  @moduledoc """
  An organization's own deposit accounts, for the platform operator: the list
  with the account each store sells services from (`:index`), and one account's
  form (`:edit`). Accounts are changed here, never made
  (`Zahlungs.Deposits.Desk`).

  Secret credentials are write-only: they are neither shown back nor kept in
  the assigns; the browser keeps what is typed.
  """
  use ZahlungsWeb, :live_view

  alias Zahlungs.{Deposits, ServiceWallets}
  alias Zahlungs.Deposits.Desk
  alias Zahlungs.Services.Provider

  @impl true
  def mount(_params, _session, socket),
    do:
      {:ok,
       assign(socket,
         page_title: "Akun deposit usaha",
         form_key: 0,
         picks: %{},
         checked: nil,
         organization: nil
       )}

  @impl true
  def handle_params(params, _url, socket),
    do: {:noreply, apply_action(socket, socket.assigns.live_action, params)}

  defp apply_action(socket, :index, %{"id" => id}), do: load(socket, id)

  defp apply_action(socket, :edit, %{"id" => id, "account_id" => account_id}) do
    case ServiceWallets.get_organization(socket.assigns.current_user, id) do
      {:ok, organization} ->
        socket |> assign(:organization, organization) |> load_account(account_id)

      {:error, _reason} ->
        not_found(socket)
    end
  end

  defp load_account(socket, id) do
    %{current_user: operator, organization: organization} = socket.assigns

    case Desk.get_account(operator, organization.id, id) do
      {:ok, account} ->
        socket |> assign(:account, account) |> update(:form_key, &(&1 + 1)) |> stored_form()

      {:error, _reason} ->
        not_found(socket)
    end
  end

  defp load(socket, id) do
    case Desk.overview(socket.assigns.current_user, id) do
      {:ok, overview} -> assign(socket, overview)
      {:error, _reason} -> not_found(socket)
    end
  end

  defp not_found(%{assigns: %{organization: %{id: id}}} = socket) do
    socket
    |> put_flash(:error, "Akun tidak ditemukan.")
    |> push_navigate(to: ~p"/platform/balances/#{id}/deposits")
  end

  defp not_found(socket) do
    socket
    |> put_flash(:error, "Usaha tidak ditemukan.")
    |> push_navigate(to: ~p"/platform/balances")
  end

  ## The form

  defp stored_form(socket) do
    account = socket.assigns.account

    assign(socket,
      form: %{
        "name" => account.name,
        "mode" => account.mode,
        "provider" => account.provider,
        "active" => to_string(account.active)
      },
      public: Deposits.public_credential_values(account),
      errors: []
    )
  end

  # What was typed, without the secrets.
  defp typed(socket, params) do
    form = Map.merge(socket.assigns.form, Map.take(params, ~w(name mode provider active)))
    public = for {key, _label, :text} <- Deposits.credential_fields(form["provider"]), do: key

    typed =
      case params["credentials"] do
        %{} = credentials -> Map.take(credentials, public)
        _ -> %{}
      end

    public = Map.merge(stored_public(socket.assigns.account, form["provider"]), typed)
    assign(socket, form: form, public: public, errors: [], checked: nil)
  end

  # What is stored is there again when its own provider is chosen back: the
  # inputs of a provider just chosen aren't in the params yet.
  defp stored_public(%{provider: provider} = account, provider),
    do: Deposits.public_credential_values(account)

  defp stored_public(_account, _other_provider), do: %{}

  @impl true
  def handle_event("validate", %{"account" => params}, socket),
    do: {:noreply, typed(socket, params)}

  def handle_event("save", %{"account" => params}, socket) do
    %{current_user: operator, organization: organization, account: account} = socket.assigns

    case Desk.update_account(operator, organization.id, account.id, params) do
      {:ok, account} ->
        {:noreply,
         socket
         |> put_flash(:info, "Akun deposit #{account.name} disimpan.")
         |> push_navigate(to: ~p"/platform/balances/#{organization.id}/deposits")}

      {:error, %Ecto.Changeset{errors: errors}} ->
        {:noreply, socket |> typed(params) |> assign(:errors, errors)}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, error_message(reason))}
    end
  end

  def handle_event("check", _params, socket) do
    %{current_user: operator, organization: organization, account: account} = socket.assigns
    {:noreply, assign(socket, :checked, Desk.check(operator, organization.id, account.id))}
  end

  # Kept here until it is saved: saving one store sends every select again,
  # which would put the others back to what is stored.
  def handle_event("pick", %{"store_id" => store_id, "account_id" => account_id}, socket),
    do: {:noreply, update(socket, :picks, &Map.put(&1, store_id, account_id))}

  def handle_event("assign", %{"store_id" => store_id, "account_id" => account_id}, socket) do
    %{current_user: operator, organization: organization} = socket.assigns

    socket =
      case Desk.assign_store(operator, organization.id, store_id, account_id) do
        {:ok, store} ->
          socket
          |> update(:picks, &Map.delete(&1, to_string(store.id)))
          |> load(organization.id)
          |> assigned_flash(store)

        {:error, reason} ->
          put_flash(socket, :error, error_message(reason))
      end

    {:noreply, socket}
  end

  defp assigned_flash(socket, %{deposit_account_id: nil} = store),
    do: put_flash(socket, :info, "#{store.name} tidak memakai akun deposit lagi.")

  defp assigned_flash(socket, store) do
    %{account: account} =
      Enum.find(socket.assigns.accounts, &(&1.account.id == store.deposit_account_id))

    put_flash(socket, :info, "Akun deposit #{account.name} disimpan untuk #{store.name}.")
  end

  defp error_message(:inactive_account), do: "Akun itu sudah nonaktif. Pilih yang lain."
  defp error_message(:not_found), do: "Toko atau akun tidak ditemukan."

  defp error_message(:not_platform_admin),
    do: "Hanya pengelola yang bisa mengubah akun deposit."

  defp checked_message({:ok, nil}), do: "Terhubung."
  defp checked_message({:ok, balance}), do: "Terhubung. Saldo #{format_price(balance)}."
  defp checked_message({:error, message}) when is_binary(message), do: message

  defp checked_message({:error, :credentials}),
    do: "Kredensial tidak bisa dibaca. Isi ulang kredensialnya."

  defp checked_message({:error, _reason}), do: "Akun ini tidak bisa diperiksa."

  defp mode_label("api"), do: "API"
  defp mode_label(_manual), do: "Manual"

  defp used_label(0), do: "belum dipakai toko"
  defp used_label(count), do: "dipakai #{count} toko"

  # The active accounts, and the one the store has now even if it is off.
  defp account_options(accounts, store) do
    for %{account: account} <- accounts,
        account.active or account.id == store.deposit_account_id do
      {if(account.active, do: account.name, else: "#{account.name} (nonaktif)"), account.id}
    end
  end

  defp mode_options,
    do: [
      {"Manual (diproses di aplikasi penyedia)", "manual"},
      {"API (Zahlungs mengirim ke penyedia)", "api"}
    ]

  # Stored credentials belong to the stored provider only.
  defp stored?(account, provider),
    do: Deposits.credentials_saved?(account) and account.provider == provider

  # The URL for the provider chosen in the form: one that names the service
  # itself has no token; another needs the account's, which exists once the
  # account is saved in api mode.
  defp callback_url(account, provider) do
    cond do
      Deposits.callback_by_ref?(%{account | provider: provider}) -> url(~p"/api/ppob/callback")
      account.callback_token -> url(~p"/api/ppob/callback/#{account.callback_token}")
      true -> nil
    end
  end

  @impl true
  def render(%{live_action: :index} = assigns) do
    ~H"""
    <div class="md3 -m-6 rounded-xl bg-surface p-4 text-on-surface sm:p-6">
      <.md_button variant="text" navigate={~p"/platform/balances/#{@organization.id}"} class="-ml-3">
        <:icon><.md_icon name="arrow_back" class="size-5" /></:icon>
        <span class="[overflow-wrap:anywhere]">{@organization.name}</span>
      </.md_button>
      <h1 class="mt-2 text-title-lg">Akun deposit sendiri</h1>
      <p :if={@accounts == []} class="mt-2 text-body-md text-on-surface-variant">
        Usaha ini tidak punya akun deposit sendiri.
      </p>

      <div :if={@accounts != []}>
        <p class="mt-1 max-w-xl text-body-md text-on-surface-variant">
          Dipakai tokonya untuk menjual layanan selama usaha ini belum memakai layanan pusat.
        </p>
        <ul class="mt-4 divide-y divide-outline-variant">
          <li :for={row <- @accounts} class="flex flex-wrap items-center justify-between gap-x-4 gap-y-1 py-3">
            <div class="min-w-0 flex-1 basis-56">
              <p class="text-body-lg [overflow-wrap:anywhere]">
                {row.account.name}
                <.md_badge tone={if row.account.active, do: "success", else: "neutral"}>
                  {if row.account.active, do: "Aktif", else: "Nonaktif"}
                </.md_badge>
              </p>
              <p class="text-body-sm text-on-surface-variant">
                {mode_label(row.account.mode)} · {used_label(row.stores)}
              </p>
            </div>
            <div class="flex items-center gap-2">
              <p class={["tabular-nums", Decimal.negative?(row.balance) && "text-error"]}>
                {format_price(row.balance)}
              </p>
              <.md_button
                variant="text"
                navigate={~p"/platform/balances/#{@organization.id}/deposits/#{row.account.id}"}
                aria-label={"Ubah #{row.account.name}"}
              >
                Ubah
              </.md_button>
            </div>
          </li>
        </ul>

        <h2 class="mt-6 text-title-md">Akun yang dipakai toko</h2>
        <form
          :for={store <- @stores}
          id={"store-account-#{store.id}"}
          phx-change="pick"
          phx-submit="assign"
          class="mt-3 flex max-w-xl flex-wrap items-end gap-3"
        >
          <input type="hidden" name="store_id" value={store.id} />
          <div class="min-w-0 flex-1 basis-56">
            <.md_text_field
              id={"store-account-select-#{store.id}"}
              type="select"
              name="account_id"
              label={if store.active, do: store.name, else: "#{store.name} (toko nonaktif)"}
              prompt="Tidak ada"
              options={account_options(@accounts, store)}
              value={Map.get(@picks, to_string(store.id), store.deposit_account_id)}
            />
          </div>
          <.md_button variant="outlined" type="submit" phx-disable-with="Menyimpan...">
            Simpan
          </.md_button>
        </form>
      </div>
    </div>
    """
  end

  def render(%{live_action: :edit} = assigns) do
    ~H"""
    <div class="md3 -m-6 rounded-xl bg-surface p-4 text-on-surface sm:p-6">
      <.md_button
        variant="text"
        navigate={~p"/platform/balances/#{@organization.id}/deposits"}
        class="-ml-3"
      >
        <:icon><.md_icon name="arrow_back" class="size-5" /></:icon>
        Akun deposit sendiri
      </.md_button>
      <h1 class="mt-2 text-title-lg [overflow-wrap:anywhere]">Ubah {@account.name}</h1>
      <p class="mt-1 text-body-md text-on-surface-variant [overflow-wrap:anywhere]">
        {@organization.name}
      </p>

      <form
        id={"deposit-account-#{@form_key}"}
        phx-change="validate"
        phx-submit="save"
        class="mt-4 max-w-xl space-y-3"
      >
        <.md_text_field
          id="account-name"
          name="account[name]"
          value={@form["name"]}
          label="Nama"
          maxlength="80"
          required
          errors={translate_errors(@errors, :name)}
        />
        <.md_text_field
          id="account-mode"
          type="select"
          name="account[mode]"
          label="Cara memproses layanan"
          options={mode_options()}
          value={@form["mode"]}
          errors={translate_errors(@errors, :mode)}
        />

        <div :if={@form["mode"] == "api"} class="space-y-3">
          <.md_text_field
            id="account-provider"
            type="select"
            name="account[provider]"
            label="Penyedia"
            prompt="Pilih penyedia"
            options={Provider.options()}
            value={@form["provider"]}
            errors={translate_errors(@errors, :provider)}
          />
          <%= for {key, label, kind} <- Deposits.credential_fields(@form["provider"]) do %>
            <.md_text_field
              :if={kind == :text}
              id={"credential-#{@form["provider"]}-#{key}-#{@form_key}"}
              name={"account[credentials][#{key}]"}
              value={@public[key]}
              label={label}
              autocomplete="off"
            />
            <%!-- The browser keeps what is typed: a re-render would empty it. --%>
            <.md_text_field
              :if={kind == :secret}
              id={"credential-#{@form["provider"]}-#{key}-#{@form_key}"}
              type="password"
              name={"account[credentials][#{key}]"}
              value=""
              label={label}
              supporting={
                if stored?(@account, @form["provider"]),
                  do: "tersimpan, kosongkan bila tidak diganti"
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
          <p :if={callback_url(@account, @form["provider"])} class="text-body-sm text-on-surface-variant">
            URL callback untuk penyedia:
            <code class="mt-1 block break-all rounded-md3-xs bg-surface-container-highest p-2 text-on-surface">{callback_url(@account, @form["provider"])}</code>
          </p>
        </div>

        <div>
          <label class="flex min-h-[44px] items-center gap-3 text-body-md">
            <input type="hidden" name="account[active]" value="false" />
            <input
              type="checkbox"
              id="account-active"
              name="account[active]"
              value="true"
              checked={@form["active"] == "true"}
              class="form-checkbox"
            /> Aktif
          </label>
          <p class="text-body-sm text-on-surface-variant">
            Selama nonaktif, toko yang memakai akun ini tidak bisa menjual layanan.
          </p>
        </div>
        <.md_button type="submit" phx-disable-with="Menyimpan...">Simpan</.md_button>
      </form>

      <section :if={@account.mode == "api"} class="mt-6 max-w-xl">
        <.md_button
          variant="outlined"
          type="button"
          phx-click="check"
          phx-disable-with="Menghubungi penyedia..."
        >
          Tes koneksi
        </.md_button>
        <p class="mt-1 text-body-sm text-on-surface-variant">
          Memakai kredensial yang sudah disimpan.
        </p>
        <p :if={@checked} id="check-result" role="status" class="mt-2 text-body-md">
          {checked_message(@checked)}
        </p>
      </section>
    </div>
    """
  end
end
