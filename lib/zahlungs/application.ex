defmodule Zahlungs.Application do
  # See https://hexdocs.pm/elixir/Application.html
  # for more information on OTP Applications
  @moduledoc false

  use Application

  require Logger

  def start(_type, _args) do
    unless Zahlungs.Mailer.delivers?() do
      Logger.warning(
        "Mailer is not configured: password-reset, confirmation and change-email " <>
          "messages will NOT be sent. Admins can reset passwords and confirm users at " <>
          "/admin/users. See docs/DEPLOYMENT.md."
      )
    end

    children = [
      # Start the Ecto repository
      Zahlungs.Repo,
      # Start the Telemetry supervisor
      ZahlungsWeb.Telemetry,
      # Start the PubSub system
      {Phoenix.PubSub, name: Zahlungs.PubSub},
      # Counts failed logins to slow down password guessing
      ZahlungsWeb.LoginThrottle,
      # Counts table orders per address to slow down spam
      ZahlungsWeb.OrderThrottle,
      # Sends PPOB services to their provider in the background
      {Task.Supervisor, name: Zahlungs.Services.TaskSupervisor},
      # Keeps vendors' catalogs in memory for a while
      Zahlungs.Services.CatalogCache,
      # Start the Endpoint (http/https)
      ZahlungsWeb.Endpoint
      # Start a worker by calling: Zahlungs.Worker.start_link(arg)
      # {Zahlungs.Worker, arg}
    ]

    # See https://hexdocs.pm/elixir/Supervisor.html
    # for other strategies and supported options
    # Prunes old login-log rows; off in tests, which own their database sandbox.
    children =
      if Application.get_env(:zahlungs, :prune_login_log, true),
        do: children ++ [Zahlungs.Accounts.LoginPruner],
        else: children

    # Settles PPOB services still pending at the provider; off in tests too.
    children =
      if Application.get_env(:zahlungs, :service_status_checker, true),
        do: children ++ [Zahlungs.Services.StatusChecker],
        else: children

    # Watches the platform operator's own balance at the provider; off in tests too.
    children =
      if Application.get_env(:zahlungs, :provider_balance_checker, true),
        do: children ++ [Zahlungs.Services.BalanceChecker],
        else: children

    opts = [strategy: :one_for_one, name: Zahlungs.Supervisor]
    Supervisor.start_link(children, opts)
  end

  # Tell Phoenix to update the endpoint configuration
  # whenever the application is updated.
  def config_change(changed, _new, removed) do
    ZahlungsWeb.Endpoint.config_change(changed, removed)
    :ok
  end
end
