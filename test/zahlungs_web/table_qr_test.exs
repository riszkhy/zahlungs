defmodule ZahlungsWeb.TableQrTest do
  use ExUnit.Case, async: true

  alias ZahlungsWeb.TableQr

  test "a domain gets no port" do
    for port <- [4000, 80, 443] do
      assert TableQr.url_for(%URI{scheme: "http", host: "kedai.example", port: port}, "abc") ==
               "http://kedai.example/m/abc"
    end

    assert TableQr.url_for(%URI{scheme: "https", host: "pos.kedai.example", port: 4000}, "abc") ==
             "https://pos.kedai.example/m/abc"
  end

  test "localhost and addresses keep their port (LAN use)" do
    assert TableQr.url_for(%URI{scheme: "http", host: "localhost", port: 4000}, "abc") ==
             "http://localhost:4000/m/abc"

    assert TableQr.url_for(%URI{scheme: "http", host: "192.168.1.10", port: 4000}, "abc") ==
             "http://192.168.1.10:4000/m/abc"

    assert TableQr.url_for(%URI{scheme: "https", host: "192.168.1.10", port: 443}, "abc") ==
             "https://192.168.1.10/m/abc"
  end

  test "any public page has a link and a QR code by the same rules" do
    assert TableQr.link("/m/abc") == TableQr.url("abc")
    assert String.ends_with?(TableQr.link("/q/abc"), "/q/abc")
    assert TableQr.qr(TableQr.url("abc")) == TableQr.svg("abc")
    assert TableQr.qr(TableQr.link("/q/abc")) =~ ~r/\A<svg/
  end
end
