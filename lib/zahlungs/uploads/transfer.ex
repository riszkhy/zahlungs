defmodule Zahlungs.Uploads.Transfer do
  @moduledoc """
  What the server's owner runs when moving files to S3 (`Release.check_uploads/0`
  and `Release.copy_uploads/0`): does the bucket work and is it private, and
  copying what is on disk. Nothing on disk is ever deleted.
  """

  alias Zahlungs.{Images, Uploads}

  @not_set "S3 belum diatur. Isi S3_ENDPOINT, S3_BUCKET, S3_ACCESS_KEY_ID, dan S3_SECRET_ACCESS_KEY."

  @doc """
  Writes, reads and deletes one small file, and tries to open it without a key.
  `{:ok, lines}` or `{:error, lines}`, the lines telling each step.
  """
  def check do
    case Uploads.s3() do
      nil -> {:error, [@not_set]}
      {client, config} -> check(client, config)
    end
  end

  defp check(client, config) do
    key = "products/0/#{Images.random_name("png")}"
    bytes = :crypto.strong_rand_bytes(64)

    case client.put(config, key, bytes, "image/png") do
      :ok ->
        read = read_back(client.get(config, key), bytes)
        public? = client.public?(config, key)
        steps = [{"Baca", read}, {"Hapus", client.delete(config, key)}]
        failed? = public? or Enum.any?(steps, fn {_step, result} -> result != :ok end)

        lines =
          ["Tulis: berhasil"] ++ Enum.map(steps, &line/1) ++ [verdict(public?, failed?)]

        {if(failed?, do: :error, else: :ok), Enum.reject(lines, &is_nil/1)}

      error ->
        {:error, [line({"Tulis", error})]}
    end
  end

  defp read_back({:ok, bytes}, bytes), do: :ok
  defp read_back({:ok, _other}, _bytes), do: {:error, :different}
  defp read_back(error, _bytes), do: error

  defp verdict(true, _failed?) do
    "BAHAYA: bucket ini publik, siapa pun bisa membuka bukti transfer. " <>
      "Ubah menjadi privat dulu di panel penyedia."
  end

  defp verdict(false, true), do: nil
  defp verdict(false, false), do: "Bucket siap dipakai, dan tidak bisa dibuka tanpa kunci."

  defp line({step, :ok}), do: "#{step}: berhasil"
  defp line({step, {:error, reason}}), do: "#{step}: gagal, #{reason(reason)}"

  defp reason(:timeout), do: "penyedia tidak menjawab"
  defp reason(:network), do: "penyedia tidak bisa dihubungi (alamat, jaringan, atau sertifikat)"
  defp reason(:not_found), do: "file tidak ada di bucket"
  defp reason(:different), do: "isinya berbeda dari yang ditulis"
  defp reason({status, nil}), do: "ditolak penyedia (#{status})"
  defp reason({status, code}), do: "ditolak penyedia (#{status} #{code})"
  defp reason(other), do: inspect(other)

  @doc """
  Uploads every stored file on disk that the bucket doesn't have in the same
  size: `{:ok, counts}`, or `{:error, counts}` when some failed (`:copied`,
  `:skipped`, `:failed`). Can be run again. A bucket that fails `check/0` gets
  nothing: `{:error, lines}`.
  """
  def copy do
    with {:ok, _lines} <- check() do
      {client, config} = Uploads.s3()

      counts =
        for key <- keys(), reduce: %{copied: 0, skipped: 0, failed: 0} do
          counts -> Map.update!(counts, copy(client, config, key), &(&1 + 1))
        end

      {if(counts.failed == 0, do: :ok, else: :error), counts}
    end
  end

  defp keys do
    for folder <- ~w(products topup_proofs),
        path <- Path.wildcard(Uploads.path(folder) <> "/*/*"),
        key = Path.relative_to(path, Uploads.dir()),
        Uploads.key?(key),
        do: key
  end

  defp copy(client, config, key) do
    with {:ok, bytes} <- File.read(Uploads.path(key)),
         :missing <- compare(client.size(config, key), byte_size(bytes)),
         :ok <- client.put(config, key, bytes, MIME.from_path(key)) do
      :copied
    else
      :same ->
        :skipped

      {:error, reason} ->
        IO.puts("#{key}: gagal, #{reason(reason)}")
        :failed
    end
  end

  defp compare({:ok, size}, size), do: :same
  defp compare({:ok, _other}, _size), do: :missing
  defp compare({:error, :not_found}, _size), do: :missing
  defp compare(error, _size), do: error
end
