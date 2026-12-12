defmodule Zahlungs.Catalog.PhotosTest do
  @moduledoc """
  Product photos on the server's disk: the type is judged by the bytes, the
  name is random, and only the organization's own files are ever deleted.
  """
  use ExUnit.Case, async: true

  alias Zahlungs.Catalog.Photos

  @jpeg <<0xFF, 0xD8, 0xFF, 0xE0>> <> "x"
  @png <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A>> <> "x"
  @webp "RIFF" <> <<0, 0, 0, 0>> <> "WEBPx"

  test "detects JPEG, PNG and WebP by their bytes only" do
    assert Photos.detect_type(@jpeg) == {:ok, "jpg"}
    assert Photos.detect_type(@png) == {:ok, "png"}
    assert Photos.detect_type(@webp) == {:ok, "webp"}
    assert Photos.detect_type("<svg xmlns=\"http://www.w3.org/2000/svg\"/>") == :error
    assert Photos.detect_type("<html><script>") == :error
    assert Photos.detect_type("RIFF1234WAVE") == :error
    assert Photos.detect_type("") == :error
  end

  test "stores under the organization's folder with a random name" do
    {:ok, address} = Photos.store(42, @png)

    assert address =~ ~r"^/uploads/products/42/[0-9a-f]{32}\.png$"
    assert Photos.path(address) |> String.starts_with?(Photos.uploads_dir())
    assert File.read!(Photos.path(address)) == @png

    {:ok, other} = Photos.store(42, @png)
    refute other == address
  end

  test "refuses what isn't an image, and what is too big" do
    assert Photos.store(42, "<svg/>") == {:error, :invalid_image}

    assert Photos.store(42, @jpeg <> :binary.copy("a", Photos.max_bytes())) ==
             {:error, :too_large}
  end

  test "deletes only its own organization's files" do
    {:ok, mine} = Photos.store(42, @jpeg)
    {:ok, theirs} = Photos.store(7, @jpeg)

    assert Photos.delete(theirs, 42) == :ok
    assert File.exists?(Photos.path(theirs))

    for bad <- [
          nil,
          "https://contoh.id/a.jpg",
          "/uploads/products/42/../../x.jpg",
          "/uploads/products/42/a.svg"
        ],
        do: assert(Photos.delete(bad, 42) == :ok)

    assert Photos.own?(mine, 42)
    refute Photos.own?(theirs, 42)

    assert Photos.delete(mine, 42) == :ok
    refute File.exists?(Photos.path(mine))
  end
end
