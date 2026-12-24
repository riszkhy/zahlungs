defmodule Zahlungs.HttpOnce do
  @moduledoc """
  One HTTP request over its own connection, sent exactly once and within a time
  limit that covers all of it, from connecting to the last byte, also when the
  caller is gone before the answer comes.

  OTP's `:httpc` can't promise that: on a 503 with a short `Retry-After` it
  waits and sends the request again by itself, for as long as the server says
  so, without regard to its timeout and even after its caller is gone.

  TLS is verified against the system's CA certificates and the host name.
  Redirects are not followed. Whole answers only: a body cut short is an error.
  """

  @doc """
  Sends the request; header names are lowercase. `{:ok, status, headers, body}`
  (names lowercase again), `{:error, :timeout}` or `{:error, :network}`; after an
  error the server may still have acted on the request.

  Options: `:timeout` in milliseconds (required); `:cacerts`, trusted instead of
  the system's (tests).
  """
  def request(method, url, headers, body, opts) do
    timeout = Keyword.fetch!(opts, :timeout)

    # A process of its own: stopping it at the limit ends whatever it waits for
    # and closes the connection. It has the limit set on itself too, for when the
    # caller is gone by then.
    {pid, monitor} =
      spawn_monitor(fn ->
        {:ok, _timer} = :timer.kill_after(timeout)
        exit({:answer, exchange(method, url, headers, body, opts)})
      end)

    receive do
      {:DOWN, ^monitor, :process, ^pid, {:answer, answer}} -> answer
      {:DOWN, ^monitor, :process, ^pid, :killed} -> {:error, :timeout}
      {:DOWN, ^monitor, :process, ^pid, _crash} -> {:error, :network}
    after
      timeout ->
        Process.exit(pid, :kill)
        Process.demonitor(monitor, [:flush])
        {:error, :timeout}
    end
  end

  defp exchange(method, url, headers, body, opts) do
    uri = URI.parse(url)

    with {:ok, socket} <- connect(uri, opts),
         :ok <- send_data(socket, message(method, uri, headers, body)),
         {:ok, status, headers} <- read_head(socket),
         {:ok, body} <- read_body(socket, method, status, headers) do
      {:ok, status, headers, body}
    else
      _error -> {:error, :network}
    end
  end

  ## Sending

  defp connect(%URI{scheme: "https"} = uri, opts) do
    options = [
      :binary,
      active: false,
      verify: :verify_peer,
      cacerts: opts[:cacerts] || :public_key.cacerts_get(),
      customize_hostname_check: [match_fun: :public_key.pkix_verify_hostname_match_fun(:https)],
      log_level: :none
    ]

    with {:ok, socket} <- :ssl.connect(to_charlist(uri.host), uri.port, options),
         do: {:ok, {:ssl, socket}}
  end

  defp connect(%URI{scheme: "http"} = uri, _opts) do
    with {:ok, socket} <-
           :gen_tcp.connect(to_charlist(uri.host), uri.port, [:binary, active: false]),
         do: {:ok, {:gen_tcp, socket}}
  end

  defp message(method, uri, headers, body) do
    target = (uri.path || "/") <> if(uri.query, do: "?" <> uri.query, else: "")

    own = [
      {"host", host(uri)},
      {"content-length", Integer.to_string(byte_size(body))},
      {"connection", "close"}
    ]

    given = Enum.map(headers, &elem(&1, 0))
    own = Enum.reject(own, fn {name, _value} -> name in given end)

    own =
      if body == "" and method in ~w(GET HEAD),
        do: List.keydelete(own, "content-length", 0),
        else: own

    lines = for {name, value} <- headers ++ own, do: [name, ": ", value, "\r\n"]

    [method, " ", target, " HTTP/1.1\r\n", lines, "\r\n", body]
  end

  defp host(%URI{port: port, scheme: scheme, host: host}),
    do: if(port == URI.default_port(scheme), do: host, else: "#{host}:#{port}")

  ## Reading. No time limits here: the caller stops the process.

  defp read_head(socket) do
    with :ok <- set(socket, packet: :http_bin),
         {:ok, {:http_response, _version, status, _reason}} <- recv(socket, 0),
         {:ok, headers} <- read_headers(socket, []) do
      # 100 Continue and the like: the answer itself is still to come.
      if status in 100..199, do: read_head(socket), else: {:ok, status, headers}
    end
  end

  defp read_headers(socket, headers) do
    case recv(socket, 0) do
      {:ok, {:http_header, _, name, _, value}} ->
        read_headers(socket, [{name |> to_string() |> String.downcase(), value} | headers])

      {:ok, :http_eoh} ->
        {:ok, Enum.reverse(headers)}

      _other ->
        :error
    end
  end

  defp read_body(_socket, "HEAD", _status, _headers), do: {:ok, ""}
  defp read_body(_socket, _method, status, _headers) when status in [204, 304], do: {:ok, ""}

  defp read_body(socket, _method, _status, headers) do
    encoding = find(headers, "transfer-encoding")
    length = find(headers, "content-length")

    cond do
      encoding && String.downcase(encoding) == "chunked" -> read_chunks(socket, [])
      encoding -> :error
      length -> with({length, ""} <- Integer.parse(length), do: read_exactly(socket, length))
      true -> with(:ok <- set(socket, packet: :raw), do: read_all(socket, []))
    end
  end

  defp find(headers, name) do
    with {_name, value} <- List.keyfind(headers, name, 0), do: String.trim(value)
  end

  defp read_exactly(_socket, 0), do: {:ok, ""}

  defp read_exactly(socket, length) when length > 0 do
    with :ok <- set(socket, packet: :raw), do: recv(socket, length)
  end

  defp read_exactly(_socket, _negative), do: :error

  defp read_chunks(socket, chunks) do
    with :ok <- set(socket, packet: :line),
         {:ok, line} <- recv(socket, 0),
         {size, rest} when size >= 0 <- Integer.parse(line, 16),
         true <- rest =~ ~r/\A\s*(?:;.*)?\r?\n\z/ do
      read_chunk(socket, size, chunks)
    else
      _other -> :error
    end
  end

  defp read_chunk(_socket, 0, chunks),
    do: {:ok, chunks |> Enum.reverse() |> IO.iodata_to_binary()}

  defp read_chunk(socket, size, chunks) do
    with {:ok, chunk} <- read_exactly(socket, size),
         {:ok, "\r\n"} <- recv(socket, 2),
         do: read_chunks(socket, [chunk | chunks])
  end

  defp read_all(socket, parts) do
    case recv(socket, 0) do
      {:ok, part} -> read_all(socket, [part | parts])
      {:error, :closed} -> {:ok, parts |> Enum.reverse() |> IO.iodata_to_binary()}
      _error -> :error
    end
  end

  defp send_data({transport, socket}, data), do: transport.send(socket, data)
  defp recv({transport, socket}, length), do: transport.recv(socket, length)

  defp set({:gen_tcp, socket}, options), do: :inet.setopts(socket, options)
  defp set({:ssl, socket}, options), do: :ssl.setopts(socket, options)
end
