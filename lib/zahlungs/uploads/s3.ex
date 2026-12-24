defmodule Zahlungs.Uploads.S3 do
  @moduledoc """
  The few S3 requests `Zahlungs.Uploads` needs, on OTP's `:httpc`, signed by
  `S3.Sign`: one object at a time, addressed `<endpoint>/<bucket>/<key>`. TLS is
  verified and no redirect is followed. Only `https://` endpoints, unless the
  config says `allow_http: true` (tests against a local server).

  An error is `:timeout`, `:network`, or `{status, code}` with the provider's
  own error code (such as `"SignatureDoesNotMatch"`) when it sent one. The
  config holds the secret key: never log it.
  """

  alias Zahlungs.Uploads.S3.Sign

  # Together under the 30 s after which LiveView gives up on a save and reloads
  # the page, losing what was typed.
  @connect_timeout 3_000
  @read_timeout 10_000
  @put_timeout 15_000
  @delete_timeout 5_000

  @doc "The settings of the bucket (`Zahlungs.Uploads.settings/1`), or nil when files stay on disk."
  def config, do: Application.get_env(:zahlungs, Zahlungs.Uploads, [])[:s3]

  @doc "Stores the bytes under the key: `:ok` or `{:error, reason}`."
  def put(config, key, bytes, content_type) do
    case request(config, "PUT", key, [{"content-type", content_type}], bytes, @put_timeout) do
      {:ok, status, _headers, _body} when status in 200..299 -> :ok
      other -> error(other)
    end
  end

  @doc "`{:ok, bytes}`, `{:error, :not_found}` or `{:error, reason}`."
  def get(config, key) do
    case request(config, "GET", key, [], "", @read_timeout) do
      {:ok, 200, _headers, body} -> {:ok, body}
      other -> other |> error() |> missing()
    end
  end

  @doc "The object's size, `{:ok, bytes}`, without fetching it. Errors as `get/2`."
  def size(config, key) do
    with {:ok, 200, headers, _body} <- request(config, "HEAD", key, [], "", @read_timeout),
         {size, ""} <- headers |> header("content-length") |> Integer.parse() do
      {:ok, size}
    else
      # An answer to HEAD has no body, so nothing names what is missing.
      {:ok, 404, _headers, _body} -> {:error, :not_found}
      {:ok, _status, _headers, _body} = other -> error(other)
      {:error, _reason} = error -> error
      _no_length -> {:error, {200, nil}}
    end
  end

  @doc "Deletes the object; one that isn't there is `:ok`."
  def delete(config, key) do
    case request(config, "DELETE", key, [], "", @delete_timeout) do
      {:ok, status, _headers, _body} when status in 200..299 ->
        :ok

      other ->
        with {:error, :not_found} <- other |> error() |> missing(), do: :ok
    end
  end

  @doc "Can anyone read the object, without a key?"
  def public?(config, key) do
    url = url(config, key)
    match?({:ok, 200, _headers, _body}, send_request("GET", url, [], "", @read_timeout))
  end

  defp request(config, method, key, headers, body, timeout) do
    url = url(config, key)
    now = DateTime.utc_now()
    headers = Sign.headers(method, url, headers, Sign.hash(body), config, config.region, now)
    send_request(method, url, headers, body, config[:timeout] || timeout)
  end

  defp url(config, key) do
    unless String.starts_with?(config.endpoint, "https://") or config[:allow_http] do
      raise ArgumentError, "S3 must be reached over HTTPS, got #{inspect(config.endpoint)}"
    end

    Enum.join([config.endpoint, config.bucket, key], "/")
  end

  defp send_request(method, url, headers, body, timeout) do
    options = [
      timeout: timeout,
      connect_timeout: min(timeout, @connect_timeout),
      autoredirect: false,
      ssl: tls_options()
    ]

    case :httpc.request(verb(method), message(method, url, headers, body), options,
           body_format: :binary
         ) do
      {:ok, {{_version, status, _reason}, headers, body}} -> {:ok, status, headers, body}
      {:error, :timeout} -> {:error, :timeout}
      {:error, _reason} -> {:error, :network}
    end
  end

  # :httpc sends the content type of a body itself.
  defp message("PUT", url, headers, body) do
    {[{_name, type}], headers} = Enum.split_with(headers, &(elem(&1, 0) == "content-type"))
    {to_charlist(url), charlists(headers), to_charlist(type), body}
  end

  defp message(_method, url, headers, _body), do: {to_charlist(url), charlists(headers)}

  defp charlists(headers),
    do: for({name, value} <- headers, do: {to_charlist(name), to_charlist(value)})

  defp verb("PUT"), do: :put
  defp verb("GET"), do: :get
  defp verb("HEAD"), do: :head
  defp verb("DELETE"), do: :delete

  defp header(headers, name) do
    Enum.find_value(headers, "", fn {key, value} ->
      if String.downcase(to_string(key)) == name, do: to_string(value)
    end)
  end

  defp error({:error, _reason} = error), do: error
  defp error({:ok, status, _headers, body}), do: {:error, {status, code(body)}}

  # A bucket that doesn't exist is a wrong setting, not a missing file.
  defp missing({:error, {404, code}}) when code in [nil, "NoSuchKey"], do: {:error, :not_found}
  defp missing(error), do: error

  defp code(body) do
    case Regex.run(~r"<Code>\s*([A-Za-z0-9._-]{1,100})\s*</Code>", body) do
      [_, code] -> code
      nil -> nil
    end
  end

  defp tls_options do
    [
      verify: :verify_peer,
      cacerts: :public_key.cacerts_get(),
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)]
    ]
  end
end
