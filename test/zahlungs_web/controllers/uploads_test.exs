defmodule ZahlungsWeb.UploadsTest do
  @moduledoc """
  `/uploads` serves stored product photos to anyone (the names are random),
  and nothing else from the uploads folder.
  """
  use ZahlungsWeb.ConnCase, async: true

  alias Zahlungs.Catalog.Photos

  @jpeg <<0xFF, 0xD8, 0xFF, 0xE0>> <> "jpeg"

  test "a stored photo is served with its type and nosniff, without a login" do
    {:ok, address} = Photos.store(42, @jpeg)
    conn = get(build_conn(), address)

    assert conn.status == 200
    assert conn.resp_body == @jpeg
    assert conn |> get_resp_header("content-type") |> hd() =~ "image/jpeg"
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
  end

  test "nothing but photos is served from the folder" do
    dir = Path.join([Photos.uploads_dir(), "products", "42"])
    File.mkdir_p!(dir)
    File.write!(Path.join(dir, "evil.svg"), "<svg onload=alert(1)/>")
    File.write!(Path.join(dir, "evil.html"), "<script>alert(1)</script>")
    File.write!(Path.join(dir, String.duplicate("b", 32) <> ".svg"), "<svg/>")

    for path <- [
          "/uploads/products/42/evil.svg",
          "/uploads/products/42/evil.html",
          "/uploads/products/42/#{String.duplicate("b", 32)}.svg",
          "/uploads/products/42/",
          "/uploads/products/42/../../../config/config.exs",
          "/uploads/"
        ] do
      conn = get(build_conn(), path)
      assert conn.status == 404, "#{path} answered #{conn.status}"
    end
  end
end
