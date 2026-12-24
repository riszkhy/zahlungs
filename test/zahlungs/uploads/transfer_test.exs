defmodule Zahlungs.Uploads.TransferTest do
  @moduledoc """
  The server's commands: does the bucket work, and copying what is on disk.
  Uses its own uploads folder, so other tests' files aren't copied.
  """
  use ExUnit.Case, async: false

  import ExUnit.CaptureIO

  alias Zahlungs.{StubS3, Uploads}
  alias Zahlungs.Uploads.Transfer

  setup do
    before = Application.fetch_env!(:zahlungs, :uploads_dir)
    dir = Path.join(System.tmp_dir!(), "zahlungs_transfer_#{System.unique_integer([:positive])}")
    Application.put_env(:zahlungs, :uploads_dir, dir)

    on_exit(fn ->
      Application.put_env(:zahlungs, :uploads_dir, before)
      File.rm_rf!(dir)
    end)
  end

  defp file(key, bytes) do
    path = Uploads.path(key)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, bytes)
    key
  end

  defp name(letter, ext \\ "jpg"), do: String.duplicate(letter, 32) <> "." <> ext

  describe "without S3 settings" do
    test "both commands say so" do
      assert {:error, [line]} = Transfer.check()
      assert line =~ "S3_ENDPOINT"
      assert Transfer.copy() == {:error, [line]}
    end
  end

  describe "check/0" do
    setup do: StubS3.turn_on()

    test "writes, reads and deletes one small file" do
      assert {:ok, lines} = Transfer.check()
      assert Enum.join(lines, "\n") =~ "Bucket siap dipakai"
      assert [{:put, key}, {:get, key}, {:delete, key}] = StubS3.requests()
      assert StubS3.objects() == %{}
      refute File.exists?(Uploads.path(key))
    end

    test "names the step that failed and the provider's code, never the secret" do
      for {action, step} <- [put: "Tulis", get: "Baca", delete: "Hapus"] do
        StubS3.fail(action, {403, "SignatureDoesNotMatch"})
        assert {:error, lines} = Transfer.check()
        StubS3.work(action)

        text = Enum.join(lines, "\n")
        assert text =~ "#{step}: gagal, ditolak penyedia (403 SignatureDoesNotMatch)"
        refute text =~ "Bucket siap dipakai"
        refute text =~ StubS3.secret()
      end
    end

    test "a file that comes back different is a failure" do
      StubS3.garble()
      assert {:error, lines} = Transfer.check()
      assert Enum.join(lines, "\n") =~ "Baca: gagal"
    end

    test "a public bucket is a failure, and the file is still deleted" do
      StubS3.make_public()
      assert {:error, lines} = Transfer.check()
      assert Enum.join(lines, "\n") =~ "bucket ini publik"
      assert StubS3.objects() == %{}
    end
  end

  describe "copy/0" do
    setup do: StubS3.turn_on()

    test "uploads what is missing or of another size, only the app's files, and keeps the disk" do
      new = file("products/1/" <> name("a"), "satu")
      proof = file("topup_proofs/2/" <> name("b", "png"), "dua")
      same = file("products/1/" <> name("c"), "tiga")
      cut = file("products/1/" <> name("d"), "empat")
      StubS3.store(same, "tiga")
      StubS3.store(cut, "em")

      file("products/1/" <> name("e") <> ".0a.part", "x")
      file("products/1/" <> name("f", "svg"), "x")
      file("lain/1/" <> name("a"), "x")

      assert Transfer.copy() == {:ok, %{copied: 3, skipped: 1, failed: 0}}

      assert StubS3.objects() == %{new => "satu", proof => "dua", same => "tiga", cut => "empat"}
      assert File.read!(Uploads.path(new)) == "satu"

      assert Transfer.copy() == {:ok, %{copied: 0, skipped: 4, failed: 0}}
    end

    test "nothing on disk is fine" do
      assert Transfer.copy() == {:ok, %{copied: 0, skipped: 0, failed: 0}}
    end

    test "a file that can't be copied is counted, and the rest go on" do
      file("products/1/" <> name("a"), "satu")
      file("products/1/" <> name("b"), "dua")
      StubS3.fail(:size)

      text =
        capture_io(fn ->
          assert Transfer.copy() == {:error, %{copied: 0, skipped: 0, failed: 2}}
        end)

      assert text =~ name("a") <> ": gagal, penyedia tidak menjawab"
    end

    test "a bucket that fails the check gets nothing" do
      file("products/1/" <> name("a"), "satu")
      StubS3.make_public()

      assert {:error, [_ | _]} = Transfer.copy()
      assert StubS3.objects() == %{}
    end
  end

  describe "the release commands" do
    setup do: StubS3.turn_on()

    test "print what happened" do
      file("products/1/" <> name("a"), "satu")
      assert capture_io(fn -> Release.check_uploads() end) =~ "Bucket siap dipakai"
      assert capture_io(fn -> Release.copy_uploads() end) =~ "1 disalin, 0 sudah ada, 0 gagal"
    end

    test "end with an error status when something failed" do
      StubS3.fail(:put, :timeout)

      for command <- [&Release.check_uploads/0, &Release.copy_uploads/0] do
        text = capture_io(fn -> assert catch_exit(command.()) == {:shutdown, 1} end)
        assert text =~ "Tulis: gagal, penyedia tidak menjawab"
      end
    end
  end
end
