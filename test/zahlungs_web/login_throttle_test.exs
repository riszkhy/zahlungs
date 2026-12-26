defmodule ZahlungsWeb.LoginThrottleTest do
  use ExUnit.Case, async: true

  alias ZahlungsWeb.LoginThrottle

  defp email, do: "throttle#{System.unique_integer([:positive])}@example.com"

  test "allows attempts up to the limit, then asks to wait" do
    email = email()
    ip = "198.51.100.1"

    for _ <- 1..5, do: assert(LoginThrottle.attempt_login(email, ip) == :ok)

    assert {:error, seconds} = LoginThrottle.attempt_login(email, ip)
    assert seconds > 0 and seconds <= 900
  end

  test "counts per email and address, ignoring case and surrounding spaces" do
    email = email()
    for _ <- 1..5, do: LoginThrottle.attempt_login(email, "198.51.100.2")

    shouted = " " <> String.upcase(email) <> " "
    assert {:error, _} = LoginThrottle.attempt_login(shouted, "198.51.100.2")
    assert LoginThrottle.attempt_login(email, "198.51.100.3") == :ok
    assert LoginThrottle.attempt_login(email(), "198.51.100.2") == :ok
  end

  test "a successful login clears the count" do
    email = email()
    for _ <- 1..5, do: LoginThrottle.attempt_login(email, "198.51.100.4")

    LoginThrottle.login_succeeded(email, "198.51.100.4")

    assert LoginThrottle.attempt_login(email, "198.51.100.4") == :ok
  end

  test "guesses sent at the same time don't get past the limit" do
    key = {:test, email()}

    allowed =
      1..200
      |> Task.async_stream(fn _ -> LoginThrottle.attempt(key) end, max_concurrency: 50)
      |> Enum.count(&(&1 == {:ok, :ok}))

    assert allowed == 5
  end

  test "one email from many addresses has a limit too, which logging in doesn't clear" do
    email = email()

    for n <- 1..50, do: assert(LoginThrottle.attempt_login(email, "203.0.113.#{n}") == :ok)
    LoginThrottle.login_succeeded(email, "203.0.113.50")

    assert LoginThrottle.attempt_login(email, "203.0.113.51") == :ok
    assert {:error, _} = LoginThrottle.attempt_login(email, "203.0.113.52")
  end

  test "a window that has passed starts again, and is swept" do
    key = {:test, email()}
    past = System.monotonic_time(:second) - 1
    :ets.insert(LoginThrottle, {key, 9, past})
    assert LoginThrottle.attempt(key) == :ok

    :ets.insert(LoginThrottle, {key, 9, past})
    send(LoginThrottle, :sweep)
    :sys.get_state(LoginThrottle)
    assert :ets.lookup(LoginThrottle, key) == []
  end
end
