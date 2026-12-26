defmodule Zahlungs.Uploads.S3.SignTest do
  @moduledoc """
  AWS Signature Version 4 against the worked examples in Amazon's own
  documentation ("Signature Calculations for the Authorization Header").
  """
  use ExUnit.Case, async: true

  alias Zahlungs.Uploads.S3.Sign

  # Amazon's published example key pair; it opens nothing.
  @credentials %{
    access_key_id: "AKIAIOSFODNN7EXAMPLE",
    secret_access_key: "wJalrXUtnFEMI/K7MDENG/bPxRfiCYEXAMPLEKEY"
  }
  @now ~U[2013-05-24 00:00:00Z]
  @host "https://examplebucket.s3.amazonaws.com"

  defp signed(method, path, headers, body) do
    Sign.headers(method, @host <> path, headers, Sign.hash(body), @credentials, "us-east-1", @now)
    |> Map.new()
  end

  test "AWS's own GET example" do
    headers = signed("GET", "/test.txt", [{"range", "bytes=0-9"}], "")

    assert headers["authorization"] ==
             "AWS4-HMAC-SHA256 " <>
               "Credential=AKIAIOSFODNN7EXAMPLE/20130524/us-east-1/s3/aws4_request, " <>
               "SignedHeaders=host;range;x-amz-content-sha256;x-amz-date, " <>
               "Signature=f0e8bdb87c964420e857bd35b5d6ed310bd44f0170aba48dd91039c6036bdb41"

    assert headers["host"] == "examplebucket.s3.amazonaws.com"
    assert headers["x-amz-date"] == "20130524T000000Z"
    assert headers["range"] == "bytes=0-9"
  end

  test "AWS's own PUT example" do
    headers =
      signed(
        "PUT",
        "/test%24file.text",
        [
          {"date", "Fri, 24 May 2013 00:00:00 GMT"},
          {"x-amz-storage-class", "REDUCED_REDUNDANCY"}
        ],
        "Welcome to Amazon S3."
      )

    assert headers["authorization"] =~
             "Signature=98ad721746da40c64f1a55b78f14c238d841ea1380cd77a1b5971af0ece108bd"
  end

  test "a port that isn't the scheme's own is part of the host" do
    headers =
      Sign.headers(
        "GET",
        "http://127.0.0.1:9000/b/k",
        [],
        Sign.hash(""),
        @credentials,
        "us-east-1",
        @now
      )

    assert {"host", "127.0.0.1:9000"} in headers
  end
end
