defmodule ZahlungsWeb.UserAuth do
  @moduledoc """
  Session-based authentication: logging users in and out, loading the current
  user, and the plugs / `on_mount` hooks that gate routes by authentication and
  by the admin role.
  """
  use ZahlungsWeb, :verified_routes

  import Plug.Conn
  import Phoenix.Controller

  require Logger

  alias Zahlungs.Accounts
  alias Zahlungs.Accounts.{Mfa, User}
  alias Zahlungs.Scope
  alias ZahlungsWeb.{ClientIp, LoginThrottle}

  # Make the remember me cookie valid for 60 days.
  # If you want bump or reduce this value, also change
  # the token expiry itself in UserToken.
  @max_age 60 * 60 * 24 * 60
  @remember_me_cookie "_zahlungs_web_user_remember_me"
  @remember_me_options [sign: true, max_age: @max_age, same_site: "Lax"]

  @doc """
  Logs the user in.

  It renews the session ID and clears the whole session
  to avoid fixation attacks. See the renew_session
  function to customize this behaviour.

  It also sets a `:live_socket_id` key in the session,
  so LiveView sessions are identified and automatically
  disconnected on log out. The line can be safely removed
  if you are not using LiveView.

  The session says that the password was right, no more: to a user with two-step
  login on it opens nothing. For them there is `begin_code_step/3`.
  """
  def log_in_user(conn, user, params \\ %{}),
    do: log_in_verified(conn, user, Accounts.generate_user_session_token(user), params)

  @doc "`log_in_user/3` with the session of `Mfa.finish_login/1`."
  def log_in_verified(conn, user, token, params) do
    user_return_to = get_session(conn, :user_return_to)

    conn
    |> renew_session()
    |> put_session(:user_token, token)
    |> put_session(:live_socket_id, live_socket_id(token))
    |> maybe_write_remember_me_cookie(token, params)
    |> redirect(to: user_return_to || signed_in_path(user))
  end

  @doc """
  A new session after one's own password change, which ended them all. When
  two-step login is on, the session this request came with had passed the code,
  so the new one has too.
  """
  def renew_login(conn, user) do
    token =
      Accounts.generate_user_session_token(user, mfa: Mfa.enabled?(conn.assigns.current_user))

    log_in_verified(conn, user, token, %{})
  end

  @doc """
  The password was right and two-step login is on: goes on to the code page. Until
  the code is right there is no session, no remember me cookie and no line in the
  login log; what they need is kept with the pending login.
  """
  def begin_code_step(conn, user, params) do
    user_return_to = get_session(conn, :user_return_to)

    kept =
      for key <- ~w(remember_me latitude longitude accuracy),
          is_binary(params[key]),
          into: %{"token" => Mfa.start_login(user)},
          do: {key, String.slice(params[key], 0, 40)}

    conn
    |> renew_session()
    |> put_session(:mfa_login, kept)
    |> put_session(:user_return_to, user_return_to)
    |> redirect(to: ~p"/users/log_in/code")
  end

  @doc """
  Runs `check`, which checks a code of `user` (`Mfa.verify/2` by default), unless
  wrong ones were given too often: then `{:error, {:throttled, message}}`. Counted
  per user, not per address: whoever gets this far has the password.
  """
  def checking_code(%User{} = user, code) when not is_function(code),
    do: checking_code(user, fn -> Mfa.verify(user, code) end)

  def checking_code(%User{} = user, check) when is_function(check, 0) do
    key = {:mfa, user.id}

    case LoginThrottle.attempt(key) do
      :ok ->
        result = check.()
        if elem(result, 0) == :ok, do: LoginThrottle.reset(key)
        result

      {:error, seconds} ->
        Logger.warning("Too many wrong login codes for user #{user.id}")

        {:error,
         {:throttled,
          "Terlalu banyak percobaan kode. Coba lagi dalam #{LoginThrottle.minutes(seconds)} menit."}}
    end
  end

  @doc "What to tell someone whose code didn't pass (`checking_code/2`, `Mfa.enable/4`)."
  def code_error({:throttled, message}), do: message
  def code_error(:reused), do: "Kode ini sudah dipakai. Tunggu kode berikutnya."
  def code_error(:invalid_recovery), do: "Kode cadangan salah atau sudah dipakai."

  def code_error(:unreadable),
    do: "Verifikasi tidak bisa diperiksa. Hubungi pengelola Zahlungs."

  def code_error(_reason), do: "Kode salah. Pastikan jam HP Anda otomatis."

  @doc """
  `:ok`, or `{:blocked, reason}`. The platform operator has no organization to be
  approved; everyone else needs an active one (and a cashier, an active store).
  """
  def allow_login(user) do
    scope = Scope.for_user(user)

    cond do
      Scope.platform_admin?(scope) -> :ok
      reason = Scope.block_reason(scope) -> {:blocked, reason}
      true -> :ok
    end
  end

  @doc """
  Writes the login down, with the position the browser gave in `params`. Where it
  was made from is bookkeeping: a failure must never keep someone from logging in.
  """
  def record_login(conn, user, params) do
    user_agent = conn |> get_req_header("user-agent") |> List.first()
    Accounts.record_login(user, params, %{ip: ClientIp.of(conn), user_agent: user_agent})
  rescue
    error -> Logger.error("Could not record the login: #{Exception.message(error)}")
  end

  defp live_socket_id(token), do: "users_sessions:#{Base.url_encode64(token)}"

  @doc """
  Closes the pages open in these sessions: a LiveView checks who is signed in
  only when it connects, so it would go on after its session has ended.
  """
  def disconnect_sessions(tokens) do
    for token <- tokens,
        do: ZahlungsWeb.Endpoint.broadcast(live_socket_id(token), "disconnect", %{})

    :ok
  end

  @doc "Turns a request away that came too often (`ZahlungsWeb.LoginThrottle`)."
  def too_many_requests(conn, seconds, path) do
    conn
    |> put_flash(
      :error,
      "Terlalu banyak permintaan. Coba lagi dalam #{LoginThrottle.minutes(seconds)} menit."
    )
    |> redirect(to: path)
    |> halt()
  end

  @doc """
  Runs `change`, which asks for `user`'s current password (its changeset has an
  error on `:current_password` when that is wrong), unless wrong ones were given
  too often: then `{:throttled, message}`. Someone at a signed-in screen must not
  be able to guess on.
  """
  def checking_password(%User{} = user, change) when is_function(change, 0) do
    key = {:current_password, user.id}

    case LoginThrottle.attempt(key) do
      :ok ->
        result = change.()
        unless wrong_password?(result), do: LoginThrottle.reset(key)
        result

      {:error, seconds} ->
        {:throttled,
         "Terlalu banyak percobaan password. Coba lagi dalam #{LoginThrottle.minutes(seconds)} menit."}
    end
  end

  defp wrong_password?({:error, %Ecto.Changeset{errors: errors}}),
    do: Keyword.has_key?(errors, :current_password)

  defp wrong_password?(_result), do: false

  @doc """
  Runs `change`, which ends `user`'s sessions or changes what they may do, and
  when it succeeds (`{:ok, _}`) closes the pages they have open. A page whose
  session still holds connects again, with the user as they are now.
  """
  def closing_pages(%User{} = user, change) when is_function(change, 0),
    do: closing_sessions(Accounts.list_session_tokens(user), change)

  @doc "`closing_pages/2` for everyone in an organization."
  def closing_organization_pages(organization_id, change) when is_function(change, 0),
    do: closing_sessions(Accounts.list_organization_session_tokens(organization_id), change)

  # The tokens are read first: the change may delete them.
  defp closing_sessions(tokens, change) do
    result = change.()
    if match?({:ok, _}, result), do: disconnect_sessions(tokens)
    result
  end

  defp maybe_write_remember_me_cookie(conn, token, %{"remember_me" => "true"}) do
    put_resp_cookie(conn, @remember_me_cookie, token, @remember_me_options)
  end

  defp maybe_write_remember_me_cookie(conn, _token, _params) do
    conn
  end

  # This function renews the session ID and erases the whole
  # session to avoid fixation attacks. If there is any data
  # in the session you may want to preserve after log in/log out,
  # you must explicitly fetch the session data before clearing
  # and then immediately set it after clearing, for example:
  #
  #     defp renew_session(conn) do
  #       preferred_locale = get_session(conn, :preferred_locale)
  #
  #       conn
  #       |> configure_session(renew: true)
  #       |> clear_session()
  #       |> put_session(:preferred_locale, preferred_locale)
  #     end
  #
  defp renew_session(conn) do
    conn
    |> configure_session(renew: true)
    |> clear_session()
  end

  @doc """
  Logs the user out.

  It clears all session data for safety. See renew_session.
  """
  def log_out_user(conn) do
    user_token = get_session(conn, :user_token)
    user_token && Accounts.delete_session_token(user_token)

    if live_socket_id = get_session(conn, :live_socket_id) do
      ZahlungsWeb.Endpoint.broadcast(live_socket_id, "disconnect", %{})
    end

    conn
    |> renew_session()
    |> delete_resp_cookie(@remember_me_cookie)
    |> redirect(to: ~p"/users/log_in")
  end

  @doc """
  Authenticates the user by looking into the session
  and remember me token.
  """
  def fetch_current_user(conn, _opts) do
    {user_token, conn} = ensure_user_token(conn)
    user = user_token && Accounts.get_user_by_session_token(user_token)

    conn
    |> assign(:current_user, user)
    |> assign(:current_scope, Scope.for_user(user, get_session(conn, :store_id)))
  end

  defp ensure_user_token(conn) do
    if user_token = get_session(conn, :user_token) do
      {user_token, name_live_socket(conn, user_token)}
    else
      conn = fetch_cookies(conn, signed: [@remember_me_cookie])

      if user_token = conn.cookies[@remember_me_cookie] do
        {user_token, conn |> put_session(:user_token, user_token) |> name_live_socket(user_token)}
      else
        {nil, conn}
      end
    end
  end

  # Without it a page can't be disconnected (`disconnect_sessions/1`, logging
  # out): a session made from the remember me cookie starts without one.
  defp name_live_socket(conn, token) do
    if get_session(conn, :live_socket_id),
      do: conn,
      else: put_session(conn, :live_socket_id, live_socket_id(token))
  end

  @doc """
  Used for routes that require the user to not be authenticated.
  """
  def redirect_if_user_is_authenticated(conn, _opts) do
    if conn.assigns[:current_user] do
      conn
      |> redirect(to: signed_in_path(conn.assigns.current_user))
      |> halt()
    else
      conn
    end
  end

  @doc """
  Used for routes that require the user to be authenticated.

  If you want to enforce the user email is confirmed before
  they use the application at all, here would be a good place.
  """
  def require_authenticated_user(conn, _opts) do
    if user = conn.assigns[:current_user] do
      require_usable_scope(conn, conn.assigns[:current_scope] || Scope.for_user(user))
    else
      conn
      |> put_flash(:error, "You must log in to access this page.")
      |> maybe_store_return_to()
      |> redirect(to: ~p"/users/log_in")
      |> halt()
    end
  end

  defp require_usable_scope(conn, scope) do
    cond do
      # The point of sale belongs to organizations; the operator has none.
      Scope.platform_admin?(scope) ->
        conn |> redirect(to: ~p"/platform/organizations") |> halt()

      # An organization that isn't (or is no longer) approved, or a cashier
      # without an active store: end the session instead of showing pages
      # that can't work.
      reason = Scope.block_reason(scope) ->
        user_token = get_session(conn, :user_token)
        user_token && Accounts.delete_session_token(user_token)

        conn
        |> renew_session()
        |> delete_resp_cookie(@remember_me_cookie)
        |> put_flash(:error, block_message(reason))
        |> redirect(to: ~p"/users/log_in")
        |> halt()

      true ->
        conn
    end
  end

  @doc "What to tell someone who can't use the application, by `Scope.block_reason/1`."
  def block_message(:pending),
    do: "Pendaftaran Anda sedang menunggu verifikasi. Anda bisa masuk setelah disetujui."

  def block_message(:rejected),
    do: "Pendaftaran Anda tidak disetujui. Hubungi kami untuk informasi lebih lanjut."

  def block_message(:suspended),
    do: "Akun bisnis Anda sedang ditangguhkan. Hubungi kami untuk mengaktifkannya kembali."

  def block_message(:no_store), do: no_store_message()
  def block_message(_reason), do: "Akun Anda tidak terhubung ke bisnis mana pun. Hubungi kami."

  @doc "Shown to a cashier who has no active store to work in."
  def no_store_message, do: "Akun Anda belum ditempatkan di toko aktif. Hubungi admin."

  @doc "Used for the platform operator's routes."
  def require_platform_admin(conn, _opts) do
    cond do
      is_nil(conn.assigns[:current_user]) ->
        conn
        |> put_flash(:error, "You must log in to access this page.")
        |> maybe_store_return_to()
        |> redirect(to: ~p"/users/log_in")
        |> halt()

      Scope.platform_admin?(conn.assigns[:current_scope]) ->
        conn

      true ->
        conn
        |> put_flash(:error, "You do not have permission to access this page.")
        |> redirect(to: ~p"/")
        |> halt()
    end
  end

  @doc """
  Handles mounting and authenticating the current_user in LiveViews.

  ## `on_mount` arguments

    * `:mount_current_user` - assigns current_user to socket assigns based on
      user_token, or nil if there's no user_token or no matching user.
    * `:ensure_authenticated` - authenticates the user, halts and redirects to
      the log in page if there's no logged in user.
    * `:ensure_admin` - authenticates and requires the user to be an admin.

  ## Examples

      defmodule ZahlungsWeb.SomeLive do
        use ZahlungsWeb, :live_view

        on_mount {ZahlungsWeb.UserAuth, :ensure_authenticated}
        ...
      end

  Or in the router:

      live_session :require_authenticated_user,
        on_mount: [{ZahlungsWeb.UserAuth, :ensure_authenticated}] do
        live "/profile", ProfileLive, :index
      end
  """
  def on_mount(:mount_current_user, _params, session, socket) do
    {:cont, mount_current_user(socket, session)}
  end

  def on_mount(:ensure_authenticated, _params, session, socket) do
    socket = mount_current_user(socket, session)

    cond do
      is_nil(socket.assigns.current_user) ->
        socket =
          socket
          |> Phoenix.LiveView.put_flash(:error, "You must log in to access this page.")
          |> Phoenix.LiveView.redirect(to: ~p"/users/log_in")

        {:halt, socket}

      Scope.platform_admin?(socket.assigns.current_scope) ->
        {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/platform/organizations")}

      # The plug ends the session on the next full request; here it is enough
      # to not mount a view that can't work.
      reason = Scope.block_reason(socket.assigns.current_scope) ->
        socket =
          socket
          |> Phoenix.LiveView.put_flash(:error, block_message(reason))
          |> Phoenix.LiveView.redirect(to: ~p"/users/log_in")

        {:halt, socket}

      true ->
        {:cont, socket}
    end
  end

  def on_mount(:ensure_platform_admin, _params, session, socket) do
    socket = mount_current_user(socket, session)

    if Scope.platform_admin?(socket.assigns.current_scope) do
      {:cont, socket}
    else
      {:halt, Phoenix.LiveView.redirect(socket, to: ~p"/users/log_in")}
    end
  end

  def on_mount(:ensure_admin, params, session, socket) do
    case on_mount(:ensure_authenticated, params, session, socket) do
      {:cont, socket} ->
        if Accounts.admin?(socket.assigns.current_user) do
          {:cont, socket}
        else
          socket =
            socket
            |> Phoenix.LiveView.put_flash(
              :error,
              "You do not have permission to access this page."
            )
            |> Phoenix.LiveView.redirect(to: ~p"/")

          {:halt, socket}
        end

      halt ->
        halt
    end
  end

  defp mount_current_user(socket, session) do
    socket =
      Phoenix.Component.assign_new(socket, :current_user, fn ->
        if user_token = session["user_token"] do
          Accounts.get_user_by_session_token(user_token)
        end
      end)

    Phoenix.Component.assign_new(socket, :current_scope, fn ->
      Scope.for_user(socket.assigns.current_user, session["store_id"])
    end)
  end

  @doc """
  Used for routes that require the user to be an admin.

  Assumes the connection has already passed through `require_authenticated_user`.
  """
  def require_admin_user(conn, _opts) do
    if Accounts.admin?(conn.assigns[:current_user]) do
      conn
    else
      conn
      |> put_flash(:error, "You do not have permission to access this page.")
      |> redirect(to: ~p"/")
      |> halt()
    end
  end

  defp maybe_store_return_to(%{method: "GET"} = conn) do
    put_session(conn, :user_return_to, current_path(conn))
  end

  defp maybe_store_return_to(conn), do: conn

  # The platform operator has no point of sale to land on.
  defp signed_in_path(%{role: "superadmin"}), do: ~p"/platform/organizations"
  defp signed_in_path(_user), do: ~p"/home"

  def put_session_layout(conn, _opts) do
    conn
    |> put_layout(html: false)
    |> put_root_layout(html: {ZahlungsWeb.Layouts, :session})
  end
end
