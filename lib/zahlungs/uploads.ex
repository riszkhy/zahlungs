defmodule Zahlungs.Uploads do
  @moduledoc """
  The one door to stored files (spec
  `docs/superpowers/specs/2026-12-24-penyimpanan-s3-design.md`): product photos
  and transfer proofs, named by a key, `products/<organization_id>/<32 hex>.<ext>`
  or `topup_proofs/<organization_id>/<32 hex>.<ext>`.

  Without S3 settings a file lives on disk, under `<uploads_dir>/<key>`. With
  them it lives in a private bucket (`Zahlungs.Uploads.S3`) and the disk holds a
  copy: a file counts as stored once the bucket has it, and one that isn't on
  disk is fetched and kept. Who may see a file is the caller's to check.
  """

  require Logger

  alias Zahlungs.Uploads.S3

  @key ~r"\A(?:products|topup_proofs)/\d{1,18}/[0-9a-f]{32}\.(?:jpg|png|webp)\z"

  @doc "The folder files are kept in (absolute)."
  def dir, do: Path.expand(Application.fetch_env!(:zahlungs, :uploads_dir))

  @doc "Where the file of a key is, or would be, on disk."
  def path(key), do: Path.join(dir(), key)

  @doc "Is this a key the app makes?"
  def key?(key), do: is_binary(key) and Regex.match?(@key, key)

  @doc """
  Stores the bytes: `:ok`, or `{:error, :storage}` with nothing stored (an
  upload that may have arrived although no answer came is deleted again, if the
  bucket lets us). Slow with S3.
  """
  def put(key, bytes) do
    case s3() do
      nil ->
        with {:error, reason} <- write(key, bytes), do: failed("store", key, reason)

      {client, config} ->
        case client.put(config, key, bytes, MIME.from_path(key)) do
          :ok -> keep_copy(key, bytes)
          {:error, reason} -> take_back(client, config, key, reason)
        end
    end
  end

  @doc """
  The file on disk, fetched from the bucket first when only that has it:
  `{:ok, path}`, `{:error, :not_found}`, or `{:error, :storage}` when the bucket
  doesn't answer.
  """
  def fetch(key) do
    cond do
      not key?(key) -> {:error, :not_found}
      File.regular?(path(key)) -> {:ok, path(key)}
      true -> download(key, s3())
    end
  end

  @doc "Deletes the file everywhere. What can't be deleted is logged, never an error."
  def delete(key) do
    with {client, config} <- s3(),
         {:error, reason} <- client.delete(config, key),
         do: failed("delete", key, reason)

    case File.rm(path(key)) do
      {:error, reason} when reason != :enoent -> failed("delete the copy of", key, reason)
      _gone -> :ok
    end

    :ok
  end

  @doc "The client and the bucket's settings, or nil when files stay on disk."
  def s3 do
    case S3.config() do
      nil -> nil
      config -> {Application.get_env(:zahlungs, __MODULE__)[:client] || S3, config}
    end
  end

  defp take_back(client, config, key, reason) do
    if reason in [:timeout, :network], do: client.delete(config, key)
    failed("upload", key, reason)
  end

  defp download(_key, nil), do: {:error, :not_found}

  defp download(key, {client, config}) do
    with {:ok, bytes} <- client.get(config, key),
         :ok <- write(key, bytes) do
      {:ok, path(key)}
    else
      {:error, :not_found} -> {:error, :not_found}
      {:error, reason} -> failed("fetch", key, reason)
    end
  end

  defp keep_copy(key, bytes) do
    with {:error, reason} <- write(key, bytes), do: failed("keep a copy of", key, reason)
    :ok
  end

  # Under another name first, so nobody ever reads half a file.
  defp write(key, bytes) do
    path = path(key)
    part = "#{path}.#{Base.encode16(:crypto.strong_rand_bytes(6), case: :lower)}.part"

    with :ok <- File.mkdir_p(Path.dirname(path)),
         :ok <- File.write(part, bytes),
         :ok <- put_in_place(part, path) do
      :ok
    else
      {:error, reason} ->
        File.rm(part)
        {:error, reason}
    end
  end

  # Windows refuses to replace a file someone is reading; a key's bytes never
  # change, so the one already there will do.
  defp put_in_place(part, path) do
    with {:error, reason} <- File.rename(part, path) do
      File.rm(part)
      if File.regular?(path), do: :ok, else: {:error, reason}
    end
  end

  defp failed(action, key, reason) do
    Logger.warning("uploads: could not #{action} #{key}: #{inspect(reason)}")
    {:error, :storage}
  end

  ## Settings

  @required ~w(S3_ENDPOINT S3_BUCKET S3_ACCESS_KEY_ID S3_SECRET_ACCESS_KEY)

  @doc """
  The bucket's settings from the server's environment (a map of names to
  values; blank counts as not set): `{:ok, config}`, `{:ok, nil}` when none is
  set, or `{:error, message}`, which never repeats a value.
  """
  def settings(env) do
    env = Map.new(["S3_REGION" | @required], &{&1, String.trim(env[&1] || "")})

    case Enum.filter(@required, &(env[&1] == "")) do
      [] -> check(env)
      @required when :erlang.map_get("S3_REGION", env) == "" -> {:ok, nil}
      missing -> {:error, "S3 storage is only partly set. Missing: #{Enum.join(missing, ", ")}"}
    end
  end

  defp check(env) do
    endpoint = String.trim_trailing(env["S3_ENDPOINT"], "/")
    region = if env["S3_REGION"] == "", do: "us-east-1", else: env["S3_REGION"]

    cond do
      not address?(endpoint) ->
        {:error, "S3_ENDPOINT must be an https:// address without the bucket's name or a path"}

      not word?(env["S3_BUCKET"]) ->
        {:error, "S3_BUCKET must be only the bucket's name"}

      not word?(region) ->
        {:error, "S3_REGION must be only the region's name"}

      true ->
        {:ok,
         %{
           endpoint: endpoint,
           bucket: env["S3_BUCKET"],
           access_key_id: env["S3_ACCESS_KEY_ID"],
           secret_access_key: env["S3_SECRET_ACCESS_KEY"],
           region: region
         }}
    end
  end

  defp address?(endpoint), do: endpoint =~ ~r"\Ahttps://[A-Za-z0-9.-]+(?::\d{1,5})?\z"
  defp word?(text), do: text =~ ~r"\A[A-Za-z0-9._-]+\z"
end
