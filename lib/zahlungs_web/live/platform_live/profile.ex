defmodule ZahlungsWeb.PlatformLive.Profile do
  @moduledoc """
  The platform operator's "Profil": who is signed in, their balance at SBI (the
  page itself asks SBI only by "Cek sekarang"), their name, their password and two-step login
  (`ZahlungsWeb.TwoFactorController`).

  The password form is an ordinary one, sent to
  `ZahlungsWeb.PlatformPasswordController`: a new session can't be written here.
  The email can't be changed: that needs mail, which production doesn't send.
  """
  use ZahlungsWeb, :live_view

  alias Zahlungs.{Accounts, LocalTime}
  alias Zahlungs.CentralServices.ProviderBalance
  alias ZahlungsWeb.{ProviderBalanceCard, TwoFactorHTML}

  @impl true
  def mount(_params, _session, socket) do
    if connected?(socket), do: ProviderBalance.subscribe()

    {:ok,
     socket
     |> assign(page_title: "Profil", name: socket.assigns.current_user.name, name_error: nil)
     |> assign(:codes_left, TwoFactorHTML.codes_left(socket.assigns.current_user))
     |> load_balance()}
  end

  defp load_balance(socket) do
    {:ok, status} = ProviderBalance.status(socket.assigns.current_user)
    assign(socket, :status, status)
  end

  @impl true
  def handle_event("check", _params, socket) do
    case ProviderBalance.check(socket.assigns.current_user) do
      :ok ->
        {:noreply, load_balance(socket)}

      {:error, reason} ->
        {:noreply, put_flash(socket, :error, ProviderBalanceCard.refused(reason))}
    end
  end

  def handle_event("type_name", params, socket),
    do: {:noreply, assign(socket, name: text(params["name"]), name_error: nil)}

  def handle_event("save_name", params, socket) do
    typed = text(params["name"])

    case save_name(socket.assigns.current_user, String.trim(typed)) do
      {:ok, user} ->
        {:noreply,
         socket
         |> assign(current_user: user, name: user.name, name_error: nil)
         |> put_flash(:info, "Nama disimpan.")}

      {:error, message} ->
        {:noreply, assign(socket, name: typed, name_error: message)}
    end
  end

  defp save_name(_user, ""), do: {:error, "Isi nama Anda."}

  defp save_name(user, name) do
    with {:error, _changeset} <- Accounts.update_user_name(user, %{name: name}),
         do: {:error, "Nama paling banyak 160 huruf."}
  end

  defp text(value) when is_binary(value), do: value
  defp text(_value), do: ""

  @impl true
  def handle_info(:provider_balance_changed, socket), do: {:noreply, load_balance(socket)}

  @impl true
  def render(assigns) do
    ~H"""
    <div class="md3 -m-6 rounded-xl bg-surface p-4 text-on-surface sm:p-6">
      <div class="max-w-xl space-y-6">
        <h1 class="text-title-lg">Profil</h1>

        <dl class="grid grid-cols-1 gap-x-4 gap-y-3 sm:grid-cols-2">
          <.fact label="Nama" value={if @current_user.name in [nil, ""], do: "-", else: @current_user.name} />
          <.fact label="Email" value={@current_user.email} />
          <.fact label="Peran" value="Pengelola Zahlungs" />
          <.fact
            label="Terdaftar sejak"
            value={@current_user.inserted_at |> LocalTime.to_local() |> Calendar.strftime("%d/%m/%Y")}
          />
        </dl>

        <ProviderBalanceCard.card :if={@status} status={@status}>
          <.account_link class="mt-2 -ml-3">Atur kredensial dan batas pengingat</.account_link>
        </ProviderBalanceCard.card>
        <section :if={is_nil(@status)} class="rounded-md3-lg bg-surface-container-high p-4">
          <h2 class="text-title-sm text-on-surface-variant">Saldo SBI</h2>
          <p class="mt-1 text-body-md">Akun SBI belum diisi.</p>
          <.account_link class="mt-2 -ml-3">Isi akun SBI</.account_link>
        </section>

        <form id="profile-name" phx-change="type_name" phx-submit="save_name" class="space-y-3">
          <h2 class="text-title-md">Ganti nama</h2>
          <.md_text_field
            id="profile-name-field"
            name="name"
            value={@name}
            label="Nama"
            autocomplete="name"
            maxlength="160"
            errors={List.wrap(@name_error)}
          />
          <.md_button type="submit" phx-disable-with="Menyimpan...">Simpan nama</.md_button>
        </form>

        <.form
          for={%{}}
          id="profile-password"
          action={~p"/platform/profile/password"}
          method="put"
          class="space-y-3"
        >
          <h2 class="text-title-md">Ganti password</h2>
          <.password name="current_password" label="Password lama" autocomplete="current-password" />
          <.password
            name="password"
            label="Password baru"
            autocomplete="new-password"
            minlength="12"
            supporting="12 sampai 72 karakter."
          />
          <.password
            name="password_confirmation"
            label="Ulangi password baru"
            autocomplete="new-password"
          />
          <p class="text-body-sm text-on-surface-variant">
            Setelah diganti, perangkat lain perlu masuk lagi.
          </p>
          <.md_button type="submit">Ganti password</.md_button>
        </.form>

        <TwoFactorHTML.section user={@current_user} left={@codes_left} />
      </div>
    </div>
    """
  end

  attr :label, :string, required: true
  attr :value, :string, required: true

  defp fact(assigns) do
    ~H"""
    <div class="min-w-0">
      <dt class="text-body-sm text-on-surface-variant">{@label}</dt>
      <dd class="break-words text-body-lg">{@value}</dd>
    </div>
    """
  end

  attr :class, :any, default: nil
  slot :inner_block, required: true

  defp account_link(assigns) do
    ~H"""
    <.md_button variant="text" navigate={~p"/platform/services/account"} class={@class}>
      {render_slot(@inner_block)}
    </.md_button>
    """
  end

  attr :name, :string, required: true
  attr :label, :string, required: true
  attr :supporting, :string, default: nil
  attr :rest, :global, include: ~w(autocomplete minlength)

  # The browser keeps what is typed: a re-render would empty it.
  defp password(assigns) do
    ~H"""
    <.md_text_field
      id={"profile-#{@name}"}
      type="password"
      name={@name}
      value=""
      label={@label}
      supporting={@supporting}
      required
      phx-update="ignore"
      {@rest}
    />
    """
  end
end
