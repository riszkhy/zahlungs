defmodule ZahlungsWeb.OrderThrottle do
  @moduledoc """
  Limits how many table orders one address may send to one table: 10 per 10
  minutes (keyed by `{address, token}`, so a shop's customers sharing its Wi-Fi
  address don't share one budget)
  (`config :zahlungs, ZahlungsWeb.OrderThrottle, max_orders: _, window_seconds: _`).
  Counts every attempt, refused ones too. Old entries are swept every window.
  """
  use GenServer

  @table __MODULE__

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Counts an attempt for `key`; false once the key is over the limit."
  def allow?(key) do
    now = now()

    count =
      case :ets.lookup(@table, key) do
        [{^key, count, expires_at}] when expires_at > now ->
          :ets.insert(@table, {key, count + 1, expires_at})
          count + 1

        _ ->
          :ets.insert(@table, {key, 1, now + config(:window_seconds)})
          1
      end

    count <= config(:max_orders)
  end

  @impl true
  def init(_opts) do
    :ets.new(@table, [:named_table, :public, :set, write_concurrency: true])
    schedule_sweep()
    {:ok, nil}
  end

  @impl true
  def handle_info(:sweep, state) do
    now = now()
    :ets.select_delete(@table, [{{:_, :_, :"$1"}, [{:"=<", :"$1", now}], [true]}])
    schedule_sweep()
    {:noreply, state}
  end

  defp schedule_sweep, do: Process.send_after(self(), :sweep, config(:window_seconds) * 1000)

  defp now, do: System.monotonic_time(:second)

  defp config(key) do
    defaults = [max_orders: 10, window_seconds: 600]
    Keyword.fetch!(Keyword.merge(defaults, Application.get_env(:zahlungs, __MODULE__, [])), key)
  end
end
