defmodule Zahlungs.HttpOnceTest do
  @moduledoc """
  `HttpOnce` against bare sockets on this machine: a request goes out exactly
  once, whatever comes back, and never takes longer than its limit.
  """
  use ExUnit.Case, async: true

  alias Zahlungs.HttpOnce

  # Answers every connection with `answer.(socket, request)`, and tells the test
  # what came in.
  defp serve(answer) do
    test = self()

    {:ok, listener} =
      :gen_tcp.listen(0, [:binary, active: false, reuseaddr: true, ip: {127, 0, 0, 1}])

    {:ok, port} = :inet.port(listener)
    start_supervised!({Task, fn -> accept(listener, answer, test) end})
    "http://127.0.0.1:#{port}"
  end

  defp accept(listener, answer, test) do
    {:ok, socket} = :gen_tcp.accept(listener)
    {:ok, request} = :gen_tcp.recv(socket, 0)
    send(test, {:request, request})
    answer.(socket, request)
    :gen_tcp.close(socket)
    accept(listener, answer, test)
  end

  defp say(text), do: fn socket, _request -> :gen_tcp.send(socket, text) end

  defp get(url, opts \\ []), do: HttpOnce.request("GET", url <> "/a", [], "", timeout(opts))
  defp timeout(opts), do: Keyword.put_new(opts, :timeout, 2_000)

  defp requests do
    receive do
      {:request, request} -> [request | requests()]
    after
      1_500 -> []
    end
  end

  test "sends the method, path, headers and body, and reads the answer" do
    url = serve(say("HTTP/1.1 200 OK\r\nContent-Length: 2\r\nX-Contoh: a\r\n\r\nok"))

    assert {:ok, 200, headers, "ok"} =
             HttpOnce.request("PUT", url <> "/a/b", [{"x-satu", "1"}], "isi", timeout: 2_000)

    assert {"x-contoh", "a"} in headers
    assert_received {:request, "PUT /a/b HTTP/1.1\r\n" <> rest}
    assert rest =~ "x-satu: 1\r\n"
    assert rest =~ "host: 127.0.0.1:"
    assert rest =~ "content-length: 3\r\n"
    assert rest =~ "connection: close\r\n"
    assert String.ends_with?(rest, "\r\n\r\nisi")
  end

  test "busy, try again: the answer comes back at once and nothing is sent again" do
    url = serve(say("HTTP/1.1 503 Busy\r\nRetry-After: 1\r\nContent-Length: 2\r\n\r\nno"))

    assert {:ok, 503, _headers, "no"} = HttpOnce.request("POST", url, [], "x", timeout: 2_000)
    assert [_one] = requests()
  end

  test "a connection closed without an answer isn't tried again" do
    url = serve(fn _socket, _request -> :ok end)

    assert HttpOnce.request("POST", url, [], "x", timeout: 2_000) == {:error, :network}
    assert [_one] = requests()
  end

  test "a body cut halfway is an error, never half a body" do
    assert get(serve(say("HTTP/1.1 200 OK\r\nContent-Length: 10\r\n\r\nhalf"))) ==
             {:error, :network}
  end

  test "a chunked body, whole or cut" do
    head = "HTTP/1.1 200 OK\r\nTransfer-Encoding: chunked\r\n\r\n"

    assert {:ok, 200, _headers, "halo dunia"} =
             get(serve(say(head <> "5\r\nhalo \r\n5;x=1\r\ndunia\r\n0\r\n\r\n")))

    stop_supervised!(Task)
    assert get(serve(say(head <> "5\r\nhalo \r\n5\r\ndu"))) == {:error, :network}
  end

  test "a body that ends with the connection" do
    assert {:ok, 200, _headers, "ok"} = get(serve(say("HTTP/1.1 200 OK\r\n\r\nok")))
  end

  test "answers without a body" do
    url = serve(say("HTTP/1.1 200 OK\r\nContent-Length: 500\r\n\r\n"))
    assert {:ok, 200, headers, ""} = HttpOnce.request("HEAD", url, [], "", timeout: 2_000)
    assert {"content-length", "500"} in headers

    stop_supervised!(Task)
    url = serve(say("HTTP/1.1 204 No Content\r\n\r\n"))
    assert {:ok, 204, _headers, ""} = HttpOnce.request("DELETE", url, [], "", timeout: 2_000)
  end

  test "an interim answer is skipped" do
    text = "HTTP/1.1 100 Continue\r\n\r\nHTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok"
    assert {:ok, 200, _headers, "ok"} = get(serve(say(text)))
  end

  test "something that isn't HTTP is an error" do
    assert get(serve(say("halo\r\n\r\n"))) == {:error, :network}
  end

  test "the limit is for all of it, also when the answer trickles in" do
    url =
      serve(fn socket, _request ->
        :gen_tcp.send(socket, "HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\n")
        for _ <- 1..20, do: :gen_tcp.send(socket, "x") && Process.sleep(50)
      end)

    {time, answer} = :timer.tc(fn -> get(url, timeout: 300) end)
    assert answer == {:error, :timeout}
    assert time < 800_000

    # Nothing is left behind in the caller's mailbox but the test's own.
    assert_received {:request, _request}
    refute_received _anything
  end

  test "the limit holds when the caller is gone and the server never answers" do
    test = self()

    url =
      serve(fn socket, _request ->
        send(test, {:connection, :gen_tcp.recv(socket, 0, 3_000)})
      end)

    caller = spawn(fn -> get(url, timeout: 500) end)
    assert_receive {:request, _request}, 2_000
    Process.exit(caller, :kill)

    assert_receive {:connection, connection}, 4_000
    assert connection == {:error, :closed}
  end

  test "nobody listening" do
    # Windows takes about two seconds to say so.
    assert get("http://127.0.0.1:1", timeout: 8_000) == {:error, :network}
  end

  # Antivirus software may put its own certificate in between, also here: then
  # only the refusal can be seen, which is what a stranger's certificate gets.
  test "https only with a certificate that is trusted and for that name" do
    {port, ca, cert} = serve_tls()
    trusted = [cacerts: [ca]]

    if sent_as_is?(port, cert) do
      assert {:ok, 200, _headers, "ok"} = get("https://localhost:#{port}", trusted)
      assert_received {:request, _request}
    end

    assert get("https://localhost:#{port}") == {:error, :network}
    assert get("https://127.0.0.1:#{port}", trusted) == {:error, :network}
    refute_received {:request, _request}
  end

  # A server for "localhost" with its own certificate authority.
  defp serve_tls do
    san = {:Extension, {2, 5, 29, 17}, false, [dNSName: ~c"localhost"]}
    key = [key: {:rsa, 2048, 65_537}, digest: :sha256]
    %{cert: ca} = root = :public_key.pkix_test_root_cert(~c"Contoh CA", key)
    chain = %{root: root, intermediates: [], peer: [extensions: [san]] ++ key}
    server = :public_key.pkix_test_data(chain)
    test = self()

    {:ok, listener} = :ssl.listen(0, server ++ [mode: :binary, active: false, log_level: :none])
    {:ok, {_address, port}} = :ssl.sockname(listener)
    start_supervised!({Task, fn -> accept_tls(listener, test) end})
    {port, ca, server[:cert]}
  end

  defp accept_tls(listener, test) do
    {:ok, socket} = :ssl.transport_accept(listener)

    with {:ok, socket} <- :ssl.handshake(socket, 2_000),
         {:ok, request} <- :ssl.recv(socket, 0, 2_000) do
      send(test, {:request, request})
      :ssl.send(socket, "HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nok")
      :ssl.close(socket)
    end

    accept_tls(listener, test)
  end

  defp sent_as_is?(port, cert) do
    {:ok, socket} =
      :ssl.connect(~c"localhost", port, [verify: :verify_none, log_level: :none], 2_000)

    {:ok, received} = :ssl.peercert(socket)
    :ssl.close(socket)
    received == cert
  end
end
