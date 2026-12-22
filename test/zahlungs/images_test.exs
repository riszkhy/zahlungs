defmodule Zahlungs.ImagesTest do
  use ExUnit.Case, async: true

  alias Zahlungs.Images

  test "an image is known by its bytes" do
    assert Images.check(<<0xFF, 0xD8, 0xFF, 0xE0, "x">>, 100) == {:ok, "jpg"}
    assert Images.check(<<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, "x">>, 100) == {:ok, "png"}
    assert Images.check("RIFF" <> <<4::32>> <> "WEBPx", 100) == {:ok, "webp"}
    assert Images.check("%PDF-1.7", 100) == {:error, :invalid_image}
    assert Images.check("", 100) == {:error, :invalid_image}
  end

  test "one above the limit is refused, one at it isn't" do
    jpeg = <<0xFF, 0xD8, 0xFF, 0xE0>>
    assert Images.check(jpeg, 4) == {:ok, "jpg"}
    assert Images.check(jpeg, 3) == {:error, :too_large}
  end

  test "names are random" do
    assert Images.random_name("png") =~ ~r/^[0-9a-f]{32}\.png$/
    refute Images.random_name("png") == Images.random_name("png")
  end
end
