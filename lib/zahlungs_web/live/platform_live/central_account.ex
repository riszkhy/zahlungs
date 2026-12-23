defmodule ZahlungsWeb.PlatformLive.CentralAccount do
  @moduledoc """
  The platform operator's "Akun SBI": the provider account for every
  organization (`Zahlungs.CentralServices`). Secret credentials are write-only:
  they are neither shown back nor kept in the assigns. The provider is asked
  only by "Tes koneksi".
  """
  use ZahlungsWeb, :live_view

  alias Zahlungs.{CentralServices, Deposits}
  alias Zahlungs.Services.Provider

  @impl true
  def mount(_params, _session, socket) do
    {:ok, account} = CentralServices.get_account(socket.assigns.current_user)

    {:ok,
     socket
     |> assign(page_title: "Akun SBI", form_key: 0, checked: nil)
     |> saved(account)}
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
         |> assign(:checked, nil)
         |> put_flash(:info, "Akun SBI disimpan.")}

      {:error, %Ecto.Changeset{errors: errors}} ->
        {:noreply, socket |> typed(params) |> assign(:errors, errors)}

      {:error, :not_platform_admin} ->
        {:noreply, put_flash(socket, :error, "Hanya pengelola yang bisa mengubah akun ini.")}
    end
  end

  def handle_event("check", _params, socket),
    do: {:noreply, assign(socket, :checked, CentralServices.check(socket.assigns.current_user))}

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

  defp checked_message({:ok, nil}), do: "Terhubung."
  defp checked_message({:ok, balance}), do: "Terhubung. Saldo SBI #{format_price(balance)}."
  defp checked_message({:error, :no_account}), do: "Isi akun SBI dulu."
  defp checked_message({:error, message}) when is_binary(message), do: message
  defp checked_message({:error, _reason}), do: "Akun ini tidak bisa diperiksa."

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
        Satu akun untuk semua usaha. Belum dipakai untuk penjualan: usaha masih menjual lewat akun deposit masing-masing.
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

      <section :if={@account} class="mt-6 max-w-xl">
        <.md_button
          variant="outlined"
          type="button"
          phx-click="check"
          phx-disable-with="Menghubungi SBI..."
        >
          Tes koneksi
        </.md_button>
        <p :if={@checked} id="check-result" role="status" class="mt-2 text-body-md">
          {checked_message(@checked)}
        </p>
      </section>
    </div>
    """
  end
end
