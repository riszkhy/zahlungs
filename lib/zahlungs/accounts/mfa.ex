defmodule Zahlungs.Accounts.Mfa do
  @moduledoc """
  Two-step login: after the password, a code from an authenticator app (TOTP) or
  one of ten one-time recovery codes. Spec:
  `docs/superpowers/specs/2026-12-27-verifikasi-dua-langkah-design.md`.

  `users.mfa_enabled_at` says it is on. A session made without the code is then
  refused by `Accounts.get_user_by_session_token/1`; between password and code
  there is only a pending login (`start_login/1`), which is no session.

  Nothing here limits guessing: codes are checked through
  `ZahlungsWeb.UserAuth.checking_code/2`. `now` is in Unix seconds.
  """
  import Ecto.Query

  require Logger

  alias Zahlungs.{Accounts, Encryption, Repo}
  alias Zahlungs.Accounts.{User, UserRecoveryCode, UserToken, UserTotp}

  # Never change them: what is stored couldn't be read any more.
  @secret_salt "mfa secret"
  @recovery_salt "mfa recovery"

  @step 30
  @setup_seconds 600
  @login_seconds 300
  @recovery_codes 10
  # Without the ones that look alike: 0 O, 1 I L.
  @alphabet ~c"23456789ABCDEFGHJKMNPQRSTUVWXYZ"

  @doc "May this user turn it on? Not a cashier: they share the shop's tablet."
  def offered?(%User{role: role}), do: role in ["admin", "superadmin"]

  @doc "Is it on for this user?"
  def enabled?(%User{mfa_enabled_at: at}), do: at != nil

  ## Turning it on and off

  @doc "Makes a new secret, to be confirmed with `enable/4` within ten minutes."
  def start_setup(%User{} = user) do
    secret = NimbleTOTP.secret()

    with_locked_user(user, fn user ->
      check_may_enable(user)

      # Written over an unfinished setup: a delete that finds nothing would lock
      # the gap, and two users at once would deadlock.
      Repo.insert!(
        %UserTotp{user_id: user.id, secret: Encryption.encrypt(secret, @secret_salt)},
        on_conflict: {:replace, [:secret, :last_used_step, :inserted_at, :updated_at]}
      )

      secret
    end)
  end

  @doc "The secret of a setup that is still to be confirmed."
  def pending_setup(%User{} = user, now \\ now()) do
    query =
      from t in setup_query(user.id, now),
        join: u in assoc(t, :user),
        where: is_nil(u.mfa_enabled_at)

    with %UserTotp{} = totp <- Repo.one(query),
         {:ok, secret} <- secret(totp) do
      {:ok, secret}
    else
      _ -> {:error, :no_setup}
    end
  end

  @doc """
  Turns it on when `code` is right for the secret of `start_setup/1`. Every
  session of the user but `session_token` ends: `{:ok, recovery_codes,
  ended_tokens}`. The codes can't be read again later.
  """
  def enable(%User{} = user, code, session_token, now \\ now()) do
    result =
      with_locked_user(user, fn user ->
        check_may_enable(user)
        totp = Repo.one(setup_query(user.id, now)) || Repo.rollback(:no_setup)
        sessions = Accounts.list_session_tokens(user)
        if session_token not in sessions, do: Repo.rollback(:no_setup)

        step =
          with {:ok, secret} <- secret(totp),
               step when is_integer(step) <- matching_step(secret, digits(code), now) do
            step
          else
            nil -> Repo.rollback(:invalid)
            {:error, reason} -> Repo.rollback(reason)
          end

        at = naive(now)
        Repo.update!(Ecto.Changeset.change(totp, last_used_step: step))
        Repo.update!(Ecto.Changeset.change(user, mfa_enabled_at: at))

        Repo.update_all(UserToken.token_and_context_query(session_token, "session"),
          set: [mfa_at: at]
        )

        ended = List.delete(sessions, session_token)

        if ended != [] do
          Repo.delete_all(
            from t in UserToken, where: t.context == "session" and t.token in ^ended
          )
        end

        {write_recovery_codes(user), ended}
      end)

    with {:ok, {codes, ended}} <- result, do: {:ok, codes, ended}
  end

  @doc """
  Turns it off and forgets the secret and the codes. The sessions stay, unless
  `end_sessions: true`: then every token of the user goes.
  """
  def disable(%User{} = user, opts \\ []) do
    with_locked_user(user, fn user ->
      check_enabled(user)
      Repo.delete_all(from t in UserTotp, where: t.user_id == ^user.id)
      delete_recovery_codes(user)

      if opts[:end_sessions], do: Repo.delete_all(UserToken.user_and_contexts_query(user, :all))

      Repo.update!(Ecto.Changeset.change(user, mfa_enabled_at: nil))
    end)
  end

  ## Checking a code

  @doc """
  Is `code` right, and not used before? Six digits are the app's, ten characters
  a recovery code. What passes is used up.
  """
  def verify(%User{} = user, code, now \\ now()) do
    case Repo.one(
           from t in UserTotp,
             join: u in assoc(t, :user),
             where: t.user_id == ^user.id and not is_nil(u.mfa_enabled_at)
         ) do
      nil ->
        {:error, :not_enabled}

      # Before either kind: the secret that is lost took the recovery codes along.
      totp ->
        with {:ok, secret} <- secret(totp),
             do: verify_code(totp, secret, digits(code), now)
    end
  end

  defp verify_code(totp, secret, code, now) do
    cond do
      code =~ ~r/\A[0-9]{6}\z/ -> verify_totp(totp, secret, code, now)
      byte_size(plain(code)) == 10 -> use_recovery_code(totp.user_id, code)
      true -> {:error, :invalid}
    end
  end

  defp verify_totp(totp, secret, code, now) do
    case matching_step(secret, code, now) do
      nil -> {:error, :invalid}
      step -> use_step(totp, step)
    end
  end

  # One statement, so that a code sent twice at the same time passes once.
  defp use_step(totp, step) do
    query =
      from t in UserTotp,
        where: t.id == ^totp.id and (is_nil(t.last_used_step) or t.last_used_step < ^step)

    case Repo.update_all(query, set: [last_used_step: step]) do
      {1, _} -> {:ok, :totp}
      {0, _} -> {:error, :reused}
    end
  end

  defp use_recovery_code(user_id, code) do
    hash = hash_recovery_code(user_id, code)

    query =
      from c in UserRecoveryCode,
        where: c.user_id == ^user_id and c.code_hash == ^hash and is_nil(c.used_at)

    # Looked up first: an update that finds nothing would lock the gap beside it.
    with %{id: id} <- Repo.one(query),
         unused = from(c in UserRecoveryCode, where: c.id == ^id and is_nil(c.used_at)),
         {1, _} <- Repo.update_all(unused, set: [used_at: NaiveDateTime.utc_now(:second)]) do
      {:ok, {:recovery, count_recovery_codes(user_id)}}
    else
      _ -> {:error, :invalid_recovery}
    end
  end

  # A phone's clock may be a little off: the step before and after count too.
  defp matching_step(secret, code, now) do
    Enum.find_value([0, -1, 1], fn offset ->
      time = now + offset * @step
      expected = NimbleTOTP.verification_code(secret, time: time)
      if Plug.Crypto.secure_compare(expected, code), do: div(time, @step)
    end)
  end

  defp digits(code) when is_binary(code), do: String.replace(code, ~r/\s/, "")
  defp digits(_code), do: ""

  # An unreadable secret (a changed `SECRET_KEY_BASE`) must never pass for "off".
  defp secret(%UserTotp{} = totp) do
    with :error <- Encryption.decrypt(totp.secret, @secret_salt) do
      Logger.error("The two-step login secret of user #{totp.user_id} can't be read")
      {:error, :unreadable}
    end
  end

  ## Recovery codes

  @doc "Ten new recovery codes; the old ones no longer work."
  def replace_recovery_codes(%User{} = user) do
    with_locked_user(user, fn user ->
      check_enabled(user)
      write_recovery_codes(user)
    end)
  end

  @doc "How many recovery codes are still unused."
  def recovery_codes_left(%User{id: id}), do: count_recovery_codes(id)

  defp count_recovery_codes(user_id) do
    Repo.aggregate(
      from(c in UserRecoveryCode, where: c.user_id == ^user_id and is_nil(c.used_at)),
      :count
    )
  end

  defp write_recovery_codes(user) do
    delete_recovery_codes(user)
    codes = for _ <- 1..@recovery_codes, do: random_code()
    now = NaiveDateTime.utc_now(:second)

    Repo.insert_all(
      UserRecoveryCode,
      for(
        code <- codes,
        do: %{user_id: user.id, code_hash: hash_recovery_code(user.id, code), inserted_at: now}
      )
    )

    codes
  end

  # Only when there are some (see `start_setup/1`).
  defp delete_recovery_codes(user) do
    query = from c in UserRecoveryCode, where: c.user_id == ^user.id
    if Repo.exists?(query), do: Repo.delete_all(query)
  end

  defp random_code do
    letters =
      for _ <- 1..10 do
        # The generator of `:crypto`, not the predictable default one.
        {n, _} = :rand.uniform_s(length(@alphabet), :crypto.rand_seed_s())
        Enum.at(@alphabet, n - 1)
      end

    {first, last} = Enum.split(letters, 5)
    "#{first}-#{last}"
  end

  defp hash_recovery_code(user_id, code) do
    Encryption.mac("#{user_id}:#{plain(code)}", @recovery_salt)
  end

  defp plain(code), do: code |> String.replace("-", "") |> String.upcase()

  ## A login waiting for its code

  @doc "The password was right: a token for the code step, good for five minutes."
  def start_login(%User{} = user) do
    {token, row} = UserToken.build_pending_login_token(user)
    Repo.insert!(row)
    token
  end

  @doc "The (active) user of a login that waits for its code, or nil."
  def pending_login(token, now \\ now()) do
    with {:ok, query} <- pending_query(token, now),
         %User{active: true} = user <-
           Repo.one(from t in query, join: u in assoc(t, :user), select: u) do
      user
    else
      _ -> nil
    end
  end

  @doc "The code was right: turns the pending login into a session, once."
  def finish_login(token) do
    now = now()

    with %User{} = user <- pending_login(token, now),
         {:ok, query} <- pending_query(token, now),
         {:ok, session_token} <- Repo.retry_transaction(fn -> exchange(query, user) end) do
      {:ok, session_token}
    else
      _ -> :error
    end
  end

  defp exchange(pending, user) do
    case Repo.delete_all(pending) do
      {1, _} -> Accounts.generate_user_session_token(user, mfa: true)
      {0, _} -> Repo.rollback(:gone)
    end
  end

  @doc "Drops a pending login."
  def cancel_login(token) do
    with {:ok, query} <- pending_query(token, now()), do: Repo.delete_all(query)
    :ok
  end

  @doc "Deletes the pending logins that are over. Returns how many."
  def prune_logins do
    over = UserToken.pending_logins_before_query(naive(now() - @login_seconds))

    # By id: a delete by context would also lock the place where new tokens go.
    from(t in over, select: t.id)
    |> Repo.all()
    |> Enum.chunk_every(500)
    |> Enum.reduce(0, fn ids, count ->
      {deleted, _} = Repo.delete_all(from t in UserToken, where: t.id in ^ids)
      count + deleted
    end)
  end

  defp pending_query(token, now) when is_binary(token),
    do: UserToken.pending_login_query(token, naive(now - @login_seconds))

  defp pending_query(_token, _now), do: :error

  ## Shared

  defp setup_query(user_id, now) do
    since = naive(now - @setup_seconds)
    from t in UserTotp, where: t.user_id == ^user_id and t.inserted_at >= ^since
  end

  # Decides on the row as it is in the database, not on the struct a page holds.
  # No organization is set at the code step, and the operator has none.
  defp with_locked_user(%User{id: id}, fun) do
    Repo.retry_transaction(fn ->
      from(u in User, where: u.id == ^id, lock: "FOR UPDATE")
      |> Repo.one!(skip_org_id: true)
      |> fun.()
    end)
  end

  defp check_may_enable(user) do
    cond do
      enabled?(user) -> Repo.rollback(:already_enabled)
      not offered?(user) -> Repo.rollback(:not_offered)
      true -> :ok
    end
  end

  defp check_enabled(user), do: enabled?(user) || Repo.rollback(:not_enabled)

  defp now, do: System.os_time(:second)

  defp naive(seconds), do: seconds |> DateTime.from_unix!() |> DateTime.to_naive()
end
