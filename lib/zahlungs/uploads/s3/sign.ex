defmodule Zahlungs.Uploads.S3.Sign do
  @moduledoc """
  AWS Signature Version 4 in the `Authorization` header, for a request whose
  whole body is known. Every header given is signed.
  """

  @algorithm "AWS4-HMAC-SHA256"

  @doc "SHA-256 of a body, as S3 wants it."
  def hash(body), do: :sha256 |> :crypto.hash(body) |> Base.encode16(case: :lower)

  @doc """
  The headers to send: the given ones (lowercase names) plus `host`,
  `x-amz-date`, `x-amz-content-sha256` and `authorization`. The path in `url`
  must already be percent-encoded; it has no query.
  """
  def headers(method, url, headers, body_hash, credentials, region, now) do
    uri = URI.parse(url)
    stamp = Calendar.strftime(now, "%Y%m%dT%H%M%SZ")
    day = String.slice(stamp, 0, 8)
    scope = "#{day}/#{region}/s3/aws4_request"

    headers =
      Enum.sort([
        {"host", host(uri)},
        {"x-amz-content-sha256", body_hash},
        {"x-amz-date", stamp} | headers
      ])

    names = Enum.map_join(headers, ";", &elem(&1, 0))
    lines = Enum.map(headers, fn {name, value} -> [name, ":", String.trim(value), "\n"] end)

    canonical =
      IO.iodata_to_binary([method, "\n", uri.path, "\n\n", lines, "\n", names, "\n", body_hash])

    to_sign = Enum.join([@algorithm, stamp, scope, hash(canonical)], "\n")

    signature =
      ("AWS4" <> credentials.secret_access_key)
      |> hmac(day)
      |> hmac(region)
      |> hmac("s3")
      |> hmac("aws4_request")
      |> hmac(to_sign)
      |> Base.encode16(case: :lower)

    authorization =
      "#{@algorithm} Credential=#{credentials.access_key_id}/#{scope}, " <>
        "SignedHeaders=#{names}, Signature=#{signature}"

    headers ++ [{"authorization", authorization}]
  end

  defp host(%URI{port: port, scheme: scheme, host: host}),
    do: if(port == URI.default_port(scheme), do: host, else: "#{host}:#{port}")

  defp hmac(key, text), do: :crypto.mac(:hmac, :sha256, key, text)
end
