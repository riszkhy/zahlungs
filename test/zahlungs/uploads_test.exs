defmodule Zahlungs.UploadsTest do
  @moduledoc """
  The one door to stored files: on disk only without S3 settings; with them in
  the bucket, the disk being a copy.
  """
  use ExUnit.Case, async: false

  import ExUnit.CaptureLog

  alias Zahlungs.{StubS3, Uploads}

  defp new_key(folder \\ "products/42"),
    do: "#{folder}/#{Base.encode16(:crypto.strong_rand_bytes(16), case: :lower)}.jpg"

  # A file where the folder should be: nothing can be written under it.
  defp unwritable_key do
    org = System.unique_integer([:positive])
    blocker = Uploads.path("products/#{org}")
    File.mkdir_p!(Path.dirname(blocker))
    File.write!(blocker, "")
    on_exit(fn -> File.rm(blocker) end)
    new_key("products/#{org}")
  end

  defp parts(key), do: Path.wildcard(Uploads.path(key) <> "*.part")

  test "only the two shapes the app makes are keys" do
    assert Uploads.key?(new_key())
    assert Uploads.key?(new_key("topup_proofs/7"))

    name = String.duplicate("a", 32)

    for bad <- [
          "products/42/x.jpg",
          "products/42/#{name}.svg",
          "products/42/#{name}.jpg.part",
          "products/42/#{name}.jpg\n",
          "products/../#{name}.jpg",
          "lain/42/#{name}.jpg",
          "/products/42/#{name}.jpg",
          nil
        ],
        do: refute(Uploads.key?(bad), inspect(bad))
  end

  describe "without S3" do
    test "files are written, found and deleted on disk" do
      key = new_key()

      assert Uploads.fetch(key) == {:error, :not_found}
      assert Uploads.put(key, "isi") == :ok
      assert Uploads.fetch(key) == {:ok, Uploads.path(key)}
      assert File.read!(Uploads.path(key)) == "isi"
      assert parts(key) == []

      assert Uploads.delete(key) == :ok
      assert Uploads.fetch(key) == {:error, :not_found}
      assert Uploads.delete(key) == :ok
    end

    test "a folder that can't be written is an error, not a crash" do
      key = unwritable_key()
      assert capture_log(fn -> assert Uploads.put(key, "isi") == {:error, :storage} end) =~ key
    end
  end

  describe "with S3" do
    setup do: StubS3.turn_on()

    test "a file goes to the bucket and a copy to disk" do
      key = new_key()

      assert Uploads.put(key, "isi") == :ok
      assert StubS3.objects() == %{key => "isi"}
      assert File.read!(Uploads.path(key)) == "isi"
    end

    test "a failed upload keeps nothing, and says why in the log without the secret" do
      key = new_key()
      StubS3.fail(:put, {403, "SignatureDoesNotMatch"})

      log = capture_log(fn -> assert Uploads.put(key, "isi") == {:error, :storage} end)

      assert log =~ key
      assert log =~ "SignatureDoesNotMatch"
      refute log =~ StubS3.secret()
      refute File.exists?(Uploads.path(key))
    end

    test "an upload whose answer came too late is taken away again" do
      key = new_key()
      StubS3.answer_puts_late()

      capture_log(fn -> assert Uploads.put(key, "isi") == {:error, :storage} end)
      assert StubS3.objects() == %{}
      refute File.exists?(Uploads.path(key))
    end

    test "a copy that can't be written doesn't undo the upload" do
      key = unwritable_key()
      assert capture_log(fn -> assert Uploads.put(key, "isi") == :ok end) =~ key
      assert StubS3.objects() == %{key => "isi"}
    end

    test "the copy is used without asking S3, even when S3 is down" do
      key = new_key()
      :ok = Uploads.put(key, "isi")
      StubS3.fail(:get)

      assert Uploads.fetch(key) == {:ok, Uploads.path(key)}
      refute {:get, key} in StubS3.requests()
    end

    test "a missing copy is fetched once and kept" do
      key = new_key()
      StubS3.store(key, "isi")

      assert {:ok, path} = Uploads.fetch(key)
      assert File.read!(path) == "isi"
      assert Uploads.fetch(key) == {:ok, path}
      assert StubS3.requests() == [{:get, key}]
    end

    test "what S3 doesn't have is not found; S3 not answering is something else" do
      key = new_key()
      assert Uploads.fetch(key) == {:error, :not_found}

      StubS3.fail(:get)
      assert capture_log(fn -> assert Uploads.fetch(key) == {:error, :storage} end) =~ key
    end

    test "something that isn't a key is never asked for" do
      assert Uploads.fetch("products/42/x.jpg") == {:error, :not_found}
      assert StubS3.requests() == []
    end

    test "many at once all get the whole file, and no half file is left" do
      key = new_key()
      bytes = :crypto.strong_rand_bytes(500_000)
      StubS3.store(key, bytes)

      read =
        1..8
        |> Enum.map(fn _ ->
          Task.async(fn ->
            {:ok, path} = Uploads.fetch(key)
            File.read!(path)
          end)
        end)
        |> Task.await_many(10_000)

      assert Enum.all?(read, &(&1 == bytes))
      assert parts(key) == []
    end

    test "deleting removes both; S3 failing is only logged" do
      key = new_key()
      :ok = Uploads.put(key, "isi")
      assert Uploads.delete(key) == :ok
      assert StubS3.objects() == %{}
      refute File.exists?(Uploads.path(key))

      :ok = Uploads.put(key, "isi")
      StubS3.fail(:delete)
      log = capture_log(fn -> assert Uploads.delete(key) == :ok end)
      assert log =~ key
      refute log =~ StubS3.secret()
      refute File.exists?(Uploads.path(key))
    end
  end

  describe "settings/1" do
    @all %{
      "S3_ENDPOINT" => "https://s3.contoh.test/",
      "S3_BUCKET" => "contoh",
      "S3_ACCESS_KEY_ID" => "contoh-id",
      "S3_SECRET_ACCESS_KEY" => "contoh-rahasia"
    }

    test "none, or only blanks: files stay on disk" do
      assert Uploads.settings(%{}) == {:ok, nil}
      assert Uploads.settings(Map.new(@all, fn {name, _} -> {name, " "} end)) == {:ok, nil}
    end

    test "all of them" do
      assert Uploads.settings(@all) ==
               {:ok,
                %{
                  endpoint: "https://s3.contoh.test",
                  bucket: "contoh",
                  access_key_id: "contoh-id",
                  secret_access_key: "contoh-rahasia",
                  region: "us-east-1"
                }}

      assert {:ok, %{region: "id-jkt"}} = Uploads.settings(Map.put(@all, "S3_REGION", " id-jkt "))
    end

    test "some of them: names what is missing, never a value" do
      assert {:error, message} =
               Uploads.settings(%{@all | "S3_BUCKET" => ""} |> Map.delete("S3_ACCESS_KEY_ID"))

      assert message =~ "S3_BUCKET"
      assert message =~ "S3_ACCESS_KEY_ID"
      refute message =~ "S3_SECRET_ACCESS_KEY"
      refute message =~ "contoh"

      assert {:error, _message} = Uploads.settings(%{"S3_REGION" => "id-jkt"})
    end

    test "an endpoint must be https:// and nothing but the address" do
      for bad <- [
            "http://s3.contoh.test",
            "s3.contoh.test",
            "https://",
            "https://s3.contoh.test/contoh",
            "https://s3.contoh.test?a=1",
            "https://contoh:isi@s3.contoh.test"
          ] do
        assert {:error, message} = Uploads.settings(%{@all | "S3_ENDPOINT" => bad})
        assert message =~ "S3_ENDPOINT"
        refute message =~ "contoh"
      end
    end

    test "a bucket or region that would break the address is refused" do
      assert {:error, message} = Uploads.settings(%{@all | "S3_BUCKET" => "contoh/foto"})
      assert message =~ "S3_BUCKET"
      assert {:error, message} = Uploads.settings(Map.put(@all, "S3_REGION", "id jkt"))
      assert message =~ "S3_REGION"
    end
  end
end
