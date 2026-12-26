defmodule ZahlungsWeb.LoginThrottle do
  @moduledoc """
  Slows down guessing: once something was tried too often, further attempts are
  refused until the window, which starts at the first one, has passed.

  An attempt is counted *before* it is made (`attempt/2`, in one step), so many
  sent at the same time can't slip past the limit; one that turns out right is
  forgotten again (`reset/1`). A login counts per email and address, and per
  email from any address with a higher limit (`attempt_login/2`): enough to stop
  guessing from many addresses, too high to lock someone out by accident.

  Counts are kept in memory (ETS) on this node, which is enough for a single
  server; they reset on restart, and old ones are swept every window. Configure
  with `config :zahlungs, ZahlungsWeb.LoginThrottle, max_attempts: 5,
  max_per_email: 50, window_seconds: 900`.

  Addresses come from `ZahlungsWeb.ClientIp`: behind a reverse proxy that isn't
  in `TRUSTED_PROXIES` everyone shares the proxy's.
  """
  use GenServer

  @table __MODULE__

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts, name: __MODULE__)

  @doc "Counts an attempt for `key`: `:ok`, or `{:error, seconds}` to wait."
  def attempt(key, limit \\ config(:max_attempts)) do
    now = now()
    :ets.select_delete(@table, [{{key, :_, :"$1"}, [{:"=<", :"$1", now}], [true]}])

    [count, expires_at] =
      :ets.update_counter(
        @table,
        key,
        [{2, 1}, {3, 0}],
        {key, 0, now + config(:window_seconds)}
      )

    if count <= limit, do: :ok, else: {:error, max(expires_at - now, 1)}
  end

  @doc "Forgets the attempts for `key`."
  def reset(key) do
    :ets.delete(@table, key)
    :ok
  end

  @doc "Counts an attempt to log in with `email` from address `ip`."
  def attempt_login(email, ip) do
    with :ok <- attempt(login_key(email, ip)),
         do: attempt(email_key(email), config(:max_per_email))
  end

  @doc """
  The password was right: this address starts anew, and this attempt no longer
  counts for the email. Failures from other addresses still do.
  """
  def login_succeeded(email, ip) do
    reset(login_key(email, ip))
    :ets.update_counter(@table, email_key(email), {2, -1, 0, 0}, {email_key(email), 0, now()})
    :ok
  end

  @doc "How long to wait, in whole minutes, for a message."
  def minutes(seconds), do: max(1, ceil(seconds / 60))

  @impl true
  def init(_opts) do
    :ets.new(@table, [:named_table, :public, :set, write_concurrency: true])
    schedule_sweep()
    {:ok, nil}
  end

  @impl true
  def handle_info(:sweep, state) do
    :ets.select_delete(@table, [{{:_, :_, :"$1"}, [{:"=<", :"$1", now()}], [true]}])
    schedule_sweep()
    {:noreply, state}
  end

  defp schedule_sweep, do: Process.send_after(self(), :sweep, config(:window_seconds) * 1000)

  defp login_key(email, ip), do: {:login, normalize(email), ip}
  defp email_key(email), do: {:login, normalize(email)}

  defp normalize(email), do: String.downcase(String.trim(email || ""))

  defp now, do: System.monotonic_time(:second)

  defp config(key) do
    defaults = [max_attempts: 5, max_per_email: 50, window_seconds: 900]
    Keyword.fetch!(Keyword.merge(defaults, Application.get_env(:zahlungs, __MODULE__, [])), key)
  end
end
