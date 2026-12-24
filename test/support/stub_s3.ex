defmodule Zahlungs.StubS3 do
  @moduledoc """
  Stands in for `Zahlungs.Uploads.S3` in tests: a bucket in memory, so no
  request ever reaches a real provider. `turn_on/0` in a setup makes
  `Zahlungs.Uploads` use it for that test. The bucket and the setting are the
  whole node's: only in tests with `async: false`.
  """

  @table :stub_s3
  @config %{
    endpoint: "https://s3.contoh.test",
    bucket: "contoh",
    access_key_id: "contoh-id",
    secret_access_key: "contoh-rahasia",
    region: "us-east-1"
  }

  @doc "Creates the table; called once from test_helper.exs."
  def start do
    parent = self()

    spawn(fn ->
      :ets.new(@table, [:named_table, :public, :ordered_set])
      send(parent, :stub_s3_ready)
      Process.sleep(:infinity)
    end)

    receive do
      :stub_s3_ready -> :ok
    end
  end

  @doc "S3 is on, with an empty bucket, until the test ends."
  def turn_on do
    before = Application.get_env(:zahlungs, Zahlungs.Uploads)
    :ets.delete_all_objects(@table)
    Application.put_env(:zahlungs, Zahlungs.Uploads, s3: @config, client: __MODULE__)

    ExUnit.Callbacks.on_exit(fn ->
      if before,
        do: Application.put_env(:zahlungs, Zahlungs.Uploads, before),
        else: Application.delete_env(:zahlungs, Zahlungs.Uploads)
    end)
  end

  def secret, do: @config.secret_access_key

  @doc "From now on `action` (`:put`, `:get`, `:size`, `:delete`) answers `{:error, reason}`."
  def fail(action, reason \\ :timeout), do: :ets.insert(@table, {{:fail, action}, reason})

  @doc "Undoes `fail/2`."
  def work(action), do: :ets.delete(@table, {:fail, action})

  @doc "How the bucket answers without a key: `:public`, `:private` (as it starts) or `:unknown`."
  def set_access(access), do: :ets.insert(@table, {{:access}, access})

  @doc "Uploads arrive, but the answer comes too late."
  def answer_puts_late, do: :ets.insert(@table, {{:late}, true})

  @doc "Reads come back with other bytes than were stored."
  def garble, do: :ets.insert(@table, {{:garble}, true})

  @doc "What was asked, oldest first: `{action, key}`."
  def requests,
    do:
      @table
      |> :ets.match({{:request, :"$1"}, :"$2"})
      |> Enum.map(fn [_n, request] -> request end)

  @doc "The bucket: key → bytes."
  def objects,
    do:
      @table
      |> :ets.match({{:object, :"$1"}, :"$2"})
      |> Map.new(fn [key, bytes] -> {key, bytes} end)

  @doc "Puts an object in the bucket without a request."
  def store(key, bytes), do: :ets.insert(@table, {{:object, key}, bytes})

  ## The client

  def config, do: @config

  def put(@config, key, bytes, _content_type) do
    answer(:put, key, fn ->
      store(key, bytes)
      if :ets.member(@table, {:late}), do: {:error, :timeout}, else: :ok
    end)
  end

  def get(@config, key) do
    answer(:get, key, fn ->
      with {:ok, bytes} <- find(key),
           do: {:ok, if(:ets.member(@table, {:garble}), do: "x" <> bytes, else: bytes)}
    end)
  end

  def size(@config, key) do
    answer(:size, key, fn ->
      with {:ok, bytes} <- find(key), do: {:ok, byte_size(bytes)}
    end)
  end

  def delete(@config, key) do
    answer(:delete, key, fn ->
      :ets.delete(@table, {:object, key})
      :ok
    end)
  end

  def access(@config, _key) do
    case :ets.lookup(@table, {:access}) do
      [{_key, access}] -> access
      [] -> :private
    end
  end

  defp find(key) do
    case :ets.lookup(@table, {:object, key}) do
      [{_key, bytes}] -> {:ok, bytes}
      [] -> {:error, :not_found}
    end
  end

  defp answer(action, key, fun) do
    :ets.insert(@table, {{:request, System.unique_integer([:monotonic])}, {action, key}})

    case :ets.lookup(@table, {:fail, action}) do
      [{_key, reason}] -> {:error, reason}
      [] -> fun.()
    end
  end
end
