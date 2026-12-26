defmodule Zahlungs.Services.BalanceChecker do
  @moduledoc """
  Every ten minutes, asks the provider for the platform operator's own balance
  (`Zahlungs.CentralServices.ProviderBalance.check_in_background/0`). Apart from
  `Zahlungs.Services.StatusChecker`, so a provider slow to answer here never
  holds up the settling of services.

  Off in tests (`config :zahlungs, :provider_balance_checker, false`).
  """
  use GenServer

  alias Zahlungs.CentralServices.ProviderBalance

  require Logger

  @interval :timer.minutes(10)
  @first_round :timer.seconds(20)

  def start_link(opts \\ []), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(_opts) do
    Process.send_after(self(), :tick, @first_round)
    {:ok, nil}
  end

  @impl true
  def handle_info(:tick, state) do
    round()
    Process.send_after(self(), :tick, @interval)
    {:noreply, state}
  end

  @doc false
  def round(check \\ &ProviderBalance.check_in_background/0) do
    check.()
  rescue
    error ->
      Logger.error("Provider balance check failed: " <> Exception.message(error))
      :error
  end
end
