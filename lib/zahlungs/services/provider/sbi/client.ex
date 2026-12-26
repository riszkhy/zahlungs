defmodule Zahlungs.Services.Provider.Sbi.Client do
  @moduledoc """
  HTTP for `Zahlungs.Services.Provider.Sbi`, through `Zahlungs.HttpOnce`: JSON
  both ways, TLS verified against the system's CA certificates and the host
  name. Only `https://` addresses, unless `allow_http: true` (tests against a
  local server).

  A request may be a payment, so it is sent exactly once: a server that is busy
  or points elsewhere gives its status back, and `status` settles the service
  later.

  Returns `{:ok, http_status, map}` (or the raw text when the body isn't JSON),
  `{:error, :timeout}` when no whole answer came in time, or `{:error, :network}`.
  """

  alias Zahlungs.HttpOnce

  @doc "POSTs `body` to `<base_url>/api/<action>`; `timeout` covers all of it."
  def post(action, body, headers, timeout, opts \\ []) do
    opts = Keyword.merge(config(), opts)
    url = Keyword.fetch!(opts, :base_url) <> "/api/" <> action
    check_scheme!(url, opts)

    headers =
      for {name, value} <- headers,
          name = String.downcase(name),
          name != "content-type",
          do: {name, value}

    headers = [{"content-type", "application/json"} | headers]
    request("POST", url, headers, Jason.encode!(body), timeout)
  end

  @doc "GETs JSON from `url` (SBI's public price list)."
  def get_json(url, timeout, opts \\ []) do
    check_scheme!(url, Keyword.merge(config(), opts))
    request("GET", url, [], "", timeout)
  end

  defp request(method, url, headers, body, timeout) do
    with {:ok, status, _headers, body} <-
           HttpOnce.request(method, url, headers, body, timeout: timeout),
         do: {:ok, status, decode(body)}
  end

  defp decode(body) do
    case Jason.decode(body) do
      {:ok, decoded} -> decoded
      {:error, _} -> body
    end
  end

  defp check_scheme!(url, opts) do
    unless String.starts_with?(url, "https://") or
             (Keyword.get(opts, :allow_http, false) and String.starts_with?(url, "http://")) do
      raise ArgumentError, "SBI must be reached over HTTPS, got #{inspect(url)}"
    end
  end

  defp config, do: Application.get_env(:zahlungs, Zahlungs.Services.Provider.Sbi, [])
end
