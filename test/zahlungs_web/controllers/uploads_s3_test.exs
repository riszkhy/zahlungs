defmodule ZahlungsWeb.UploadsS3Test do
  @moduledoc "`/uploads` when product photos live in S3."
  use ZahlungsWeb.ConnCase, async: false

  import ExUnit.CaptureLog
  import Zahlungs.StoresFixtures

  alias Zahlungs.Catalog.Photos
  alias Zahlungs.{Catalog, StubS3}

  @jpeg <<0xFF, 0xD8, 0xFF, 0xE0>> <> "jpeg"

  setup do
    StubS3.turn_on()

    {:ok, product} =
      Catalog.create_product(store_scope(), %{name: "Kopi contoh", price: 1000},
        photo: {:upload, @jpeg}
      )

    File.rm!(Photos.path(product.image_url))
    %{address: product.image_url}
  end

  test "a photo only S3 has is served like any other", %{address: address} do
    conn = get(build_conn(), address)

    assert conn.status == 200
    assert conn.resp_body == @jpeg
    assert conn |> get_resp_header("content-type") |> hd() =~ "image/jpeg"
    assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
  end

  test "a made-up address is a 404 without asking S3", %{address: address} do
    before = StubS3.requests()
    name = String.duplicate("a", 32) <> ".jpg"

    for path <- [
          Path.dirname(address) <> "/" <> name,
          "/uploads/products/#{String.duplicate("9", 40)}/" <> name
        ],
        do: assert(get(build_conn(), path).status == 404)

    assert StubS3.requests() == before
  end

  test "S3 down: a 503 no browser keeps", %{address: address} do
    StubS3.fail(:get)
    capture_log(fn -> send(self(), get(build_conn(), address)) end)
    assert_received %Plug.Conn{} = conn

    assert conn.status == 503
    assert get_resp_header(conn, "cache-control") == ["no-store"]

    StubS3.work(:get)
    assert get(build_conn(), address).status == 200
  end
end
