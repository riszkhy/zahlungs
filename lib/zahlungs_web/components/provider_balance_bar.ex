defmodule ZahlungsWeb.ProviderBalanceBar do
  @moduledoc """
  The warning above every page of the platform operator while their own balance
  at the provider is low, gone or can't be checked
  (`Zahlungs.CentralServices.ProviderBalance`).

  `on_mount` of the platform's `live_session` puts what to warn of in
  `:provider_warning` and keeps it current; the app layout shows it with
  `bar/1`. Akun SBI does without: it shows all of it itself, and handles
  `:provider_balance_changed` on its own.
  """
  use ZahlungsWeb, :html

  alias Phoenix.LiveView
  alias Zahlungs.CentralServices.ProviderBalance
  alias Zahlungs.LocalTime

  def on_mount(:default, _params, _session, socket) do
    if socket.view == ZahlungsWeb.PlatformLive.CentralAccount do
      {:cont, socket}
    else
      if LiveView.connected?(socket), do: ProviderBalance.subscribe()

      {:cont,
       socket
       |> load()
       |> LiveView.attach_hook(:provider_balance, :handle_info, &changed/2)}
    end
  end

  @doc false
  def changed(:provider_balance_changed, socket), do: {:halt, load(socket)}
  def changed(_message, socket), do: {:cont, socket}

  # An operator who has lost the role meanwhile is told nothing.
  defp load(socket) do
    warning =
      case ProviderBalance.status(socket.assigns.current_user) do
        {:ok, %{level: level} = status} when not is_nil(level) -> status
        _ -> nil
      end

    Phoenix.Component.assign(socket, :provider_warning, warning)
  end

  attr :status, :map, required: true, doc: "`ProviderBalance.status/1`, with a level"
  attr :now, :any, default: nil, doc: "the time in UTC, now unless given (tests)"

  def bar(assigns) do
    assigns = assign(assigns, :now, assigns.now || NaiveDateTime.utc_now())

    ~H"""
    <div
      id="provider-balance-bar"
      role="status"
      class={[
        "md3 mt-2 flex flex-wrap items-center gap-x-3 gap-y-1 rounded-xl px-4 py-2 text-body-md",
        if(@status.level == :empty,
          do: "bg-error-container text-on-error-container",
          else: "bg-warning-container text-on-warning-container"
        )
      ]}
    >
      <.md_icon name={if @status.level == :empty, do: "error", else: "warning"} class="size-5" />
      <p class="min-w-0 flex-1 basis-60">{text(@status, @now)}</p>
      <.link navigate={~p"/platform/services/account"} class="py-2 font-medium underline">
        Lihat
      </.link>
    </div>
    """
  end

  defp text(%{level: :low} = status, now),
    do: "Saldo SBI menipis: #{format_price(status.balance)}#{checked(status, " · ", now)}"

  defp text(%{level: :empty} = status, now),
    do: "Saldo SBI habis: #{format_price(status.balance)}#{checked(status, " · ", now)}"

  defp text(%{level: :unreachable} = status, now) do
    last =
      if status.balance,
        do: " · terakhir #{format_price(status.balance)}#{checked(status, ", ", now)}",
        else: ""

    "Saldo SBI tidak bisa dicek sejak #{time(status.failing_since, now)}#{last}"
  end

  defp checked(%{checked_at: nil}, _separator, _now), do: ""
  defp checked(%{checked_at: at}, separator, now), do: "#{separator}dicek #{time(at, now)}"

  # The time alone on the day itself, by the default zone's clock.
  defp time(at, now) do
    local = LocalTime.to_local(at)

    today? =
      NaiveDateTime.to_date(local) == now |> LocalTime.to_local() |> NaiveDateTime.to_date()

    Calendar.strftime(local, if(today?, do: "%H:%M", else: "%d %b %Y %H:%M"))
  end
end
