defmodule Zahlungs.Uploads.S3Test do
  @moduledoc """
  `Uploads.S3` against a server on this machine (never a real provider): what
  is sent, and how each answer is read.
  """
  use ExUnit.Case, async: true

  alias Zahlungs.Uploads.S3

  @key "products/42/0123456789abcdef0123456789abcdef.jpg"

  defmodule S3Like do
    @moduledoc false
    import Plug.Conn

    def init(test), do: test

    def call(conn, test) do
      {:ok, body, conn} = read_body(conn)
      send(test, {:request, conn.method, conn.request_path, Map.new(conn.req_headers), body})
      answer(conn, conn.path_info)
    end

    defp answer(conn, ["good" | _]) do
      case conn.method do
        "PUT" -> send_resp(conn, 200, "")
        "DELETE" -> send_resp(conn, 204, "")
        _get_or_head -> send_resp(conn, 200, "bytes")
      end
    end

    defp answer(conn, ["missing" | _]),
      do: send_resp(conn, 404, "<Error><Code>NoSuchKey</Code></Error>")

    defp answer(conn, ["nobucket" | _]),
      do: send_resp(conn, 404, "<Error><Code>NoSuchBucket</Code></Error>")

    defp answer(conn, ["refused" | _]) do
      send_resp(
        conn,
        403,
        ~s(<?xml version="1.0"?><Error><Code>SignatureDoesNotMatch</Code></Error>)
      )
    end

    defp answer(conn, ["moved" | _]),
      do: conn |> put_resp_header("location", "/good/x") |> send_resp(301, "")

    defp answer(conn, ["busy" | _]),
      do: conn |> put_resp_header("retry-after", "1") |> send_resp(503, "")

    defp answer(conn, ["slow" | _]) do
      Process.sleep(400)
      send_resp(conn, 200, "")
    end

    defp answer(conn, ["private" | _]) do
      signed? = get_req_header(conn, "authorization") != []
      if signed?, do: send_resp(conn, 200, "bytes"), else: send_resp(conn, 403, "")
    end
  end

  setup do
    ref = :"s3_like_#{System.unique_integer([:positive])}"

    start_supervised!(
      {Plug.Cowboy, scheme: :http, plug: {S3Like, self()}, options: [port: 0, ref: ref]}
    )

    %{endpoint: "http://127.0.0.1:#{:ranch.get_port(ref)}"}
  end

  defp config(endpoint, bucket, extra \\ %{}) do
    Map.merge(
      %{
        endpoint: endpoint,
        bucket: bucket,
        access_key_id: "contoh-id",
        secret_access_key: "contoh-rahasia",
        region: "us-east-1",
        allow_http: true
      },
      extra
    )
  end

  test "puts the bytes under <bucket>/<key>, signed, with their type", ctx do
    assert S3.put(config(ctx.endpoint, "good"), @key, "isi", "image/jpeg") == :ok

    assert_received {:request, "PUT", path, headers, "isi"}
    assert path == "/good/" <> @key
    assert headers["content-type"] == "image/jpeg"
    assert headers["authorization"] =~ "Credential=contoh-id/"
    assert headers["x-amz-content-sha256"] == S3.Sign.hash("isi")
    refute inspect(headers) =~ "contoh-rahasia"
  end

  test "gets the bytes and their size", ctx do
    assert S3.get(config(ctx.endpoint, "good"), @key) == {:ok, "bytes"}
    assert_received {:request, "GET", _path, _headers, ""}

    assert S3.size(config(ctx.endpoint, "good"), @key) == {:ok, 5}
    assert_received {:request, "HEAD", _path, _headers, ""}
  end

  test "a missing object is told apart from a missing bucket", ctx do
    missing = config(ctx.endpoint, "missing")
    assert S3.get(missing, @key) == {:error, :not_found}
    assert S3.size(missing, @key) == {:error, :not_found}
    assert S3.delete(missing, @key) == :ok

    nobucket = config(ctx.endpoint, "nobucket")
    assert S3.get(nobucket, @key) == {:error, {404, "NoSuchBucket"}}
    assert S3.put(nobucket, @key, "isi", "image/jpeg") == {:error, {404, "NoSuchBucket"}}
  end

  test "deletes", ctx do
    assert S3.delete(config(ctx.endpoint, "good"), @key) == :ok
    assert_received {:request, "DELETE", _path, _headers, ""}
  end

  test "a refusal keeps its status and the provider's code", ctx do
    refused = config(ctx.endpoint, "refused")
    assert S3.get(refused, @key) == {:error, {403, "SignatureDoesNotMatch"}}

    assert S3.put(refused, @key, "isi", "image/jpeg") ==
             {:error, {403, "SignatureDoesNotMatch"}}

    # An answer to HEAD has no body to name the reason.
    assert S3.size(refused, @key) == {:error, {403, nil}}
  end

  test "a redirect isn't followed", ctx do
    assert S3.get(config(ctx.endpoint, "moved"), @key) == {:error, {301, nil}}
    assert_received {:request, "GET", "/moved/" <> _, _headers, _body}
    refute_received {:request, "GET", "/good/" <> _, _headers, _body}
  end

  test "no answer in time is a timeout, a closed port a network error", ctx do
    assert S3.get(config(ctx.endpoint, "slow", %{timeout: 100}), @key) == {:error, :timeout}
    assert S3.get(config("http://127.0.0.1:1", "good"), @key) == {:error, :network}
  end

  test "a busy provider is an answer, not something to wait for", ctx do
    busy = config(ctx.endpoint, "busy")
    assert S3.get(busy, @key) == {:error, {503, nil}}
    assert S3.put(busy, @key, "isi", "image/jpeg") == {:error, {503, nil}}
  end

  test "access asks without a signature; only a refusal means private", ctx do
    assert S3.access(config(ctx.endpoint, "private"), @key) == :private
    assert_received {:request, "GET", _path, headers, ""}
    refute Map.has_key?(headers, "authorization")

    assert S3.access(config(ctx.endpoint, "good"), @key) == :public

    for unsure <- [
          config(ctx.endpoint, "busy"),
          config(ctx.endpoint, "moved"),
          config(ctx.endpoint, "slow", %{timeout: 100})
        ],
        do: assert(S3.access(unsure, @key) == :unknown)
  end

  test "an http endpoint is refused", ctx do
    config = config(ctx.endpoint, "good", %{allow_http: false})
    error = assert_raise ArgumentError, fn -> S3.get(config, @key) end
    refute error.message =~ "contoh-rahasia"
    refute_received {:request, _method, _path, _headers, _body}
  end
end
