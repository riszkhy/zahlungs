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
        access = client.access(config, key)
        steps = [{"Baca", read}, {"Hapus", client.delete(config, key)}]
        works? = Enum.all?(steps, fn {_step, result} -> result == :ok end)

        {if(works? and access == :private, do: :ok, else: :error),
         ["Tulis: berhasil"] ++ Enum.map(steps, &line/1) ++ verdict(access, works?)}

      error ->
        {:error, [line({"Tulis", error})]}
    end
  end

  defp read_back({:ok, bytes}, bytes), do: :ok
  defp read_back({:ok, _other}, _bytes), do: {:error, :different}
  defp read_back(error, _bytes), do: error

  defp verdict(:public, _works?) do
    [
      "BAHAYA: bucket ini publik, siapa pun bisa membuka bukti transfer. " <>
        "Ubah menjadi privat dulu di panel penyedia."
    ]
  end

  defp verdict(_access, false), do: []
  defp verdict(:private, true), do: ["Bucket siap dipakai, dan tidak bisa dibuka tanpa kunci."]

  defp verdict(:unknown, true),
    do: ["Privat atau tidaknya bucket ini belum bisa dipastikan. Jalankan lagi sebentar lagi."]

  defp line({step, :ok}), do: "#{step}: berhasil"
  defp line({step, {:error, reason}}), do: "#{step}: gagal, #{reason(reason)}"

  defp reason(:timeout), do: "penyedia tidak menjawab"
  defp reason(:network), do: "penyedia tidak bisa dihubungi (alamat, jaringan, atau sertifikat)"
  defp reason(:not_found), do: "file tidak ada di bucket"

  defp reason(:other_size) do
    "ukurannya berbeda dari yang di bucket. Yang di bucket dibiarkan; " <>
      "kemungkinan salinan di disk ini yang rusak"
  end

  defp reason(:different), do: "isinya berbeda dari yang ditulis"
  defp reason({status, nil}), do: "ditolak penyedia (#{status})"
  defp reason({status, code}), do: "ditolak penyedia (#{status} #{code})"
  defp reason(other), do: inspect(other)

  @doc """
  Uploads every stored file on disk that the bucket doesn't have. Can be run
  again. `{:ok, counts}`, or `{:error, counts}` when some failed: per folder
  (`"products"`, `"topup_proofs"`) how many were `:copied`, `:skipped` (there
  already) or `:failed`. A file of another size than the bucket's fails: a
  key's bytes never change, so the copy on disk is the damaged one.

  `{:error, lines}` without copying anything when the bucket fails `check/0`,
  or the files can't be read: an unreadable folder must not look empty.
  """
  def copy do
    with {:ok, _lines} <- check(),
         {:ok, keys} <- keys() do
      {client, config} = Uploads.s3()

      counts =
        Map.new(keys, fn {folder, keys} ->
          {folder, keys |> Enum.map(&copy(client, config, &1)) |> count()}
        end)

      failed? = Enum.any?(counts, fn {_folder, counted} -> counted.failed > 0 end)
      {if(failed?, do: :error, else: :ok), counts}
    end
  end

  defp count(results) do
    for result <- [:copied, :skipped, :failed],
        into: %{},
        do: {result, Enum.count(results, &(&1 == result))}
  end

  defp keys do
    with {:ok, _names} <- list(Uploads.dir()),
         {:ok, products} <- keys("products"),
         {:ok, proofs} <- keys("topup_proofs"),
         do: {:ok, %{"products" => products, "topup_proofs" => proofs}}
  end

  # The app makes a folder with its first file: one that isn't there is empty.
  defp keys(folder) do
    if File.exists?(Uploads.path(folder)) do
      with {:ok, organizations} <- list(Uploads.path(folder)) do
        organizations
        |> Enum.map(&"#{folder}/#{&1}")
        |> Enum.filter(&File.dir?(Uploads.path(&1)))
        |> Enum.reduce_while({:ok, []}, &add_keys/2)
      end
    else
      {:ok, []}
    end
  end

  defp add_keys(folder, {:ok, keys}) do
    case list(Uploads.path(folder)) do
      {:ok, names} ->
        found = names |> Enum.map(&"#{folder}/#{&1}") |> Enum.filter(&Uploads.key?/1)
        {:cont, {:ok, keys ++ found}}

      error ->
        {:halt, error}
    end
  end

  defp list(path) do
    with {:error, reason} <- File.ls(path) do
      {:error,
       [
         "Folder #{path} tidak bisa dibaca (#{:file.format_error(reason)}). " <>
           "Periksa UPLOADS_DIR, volume Docker, dan izin foldernya."
       ]}
    end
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
  defp compare({:ok, _other}, _size), do: {:error, :other_size}
  defp compare({:error, :not_found}, _size), do: :missing
  # A key without the right to list gets this for what isn't there; the upload
  # itself will tell.
  defp compare({:error, {403, _code}}, _size), do: :missing
  defp compare(error, _size), do: error
end
