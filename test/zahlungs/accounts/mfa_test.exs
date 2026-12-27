defmodule Zahlungs.Accounts.MfaTest do
  # Not async: these make several tokens each, and a test beside them that ends
  # all of a user's tokens locks the end of the index until it is over: deadlock.
  use Zahlungs.DataCase, async: false

  import Ecto.Query
  import ExUnit.CaptureLog
  import Zahlungs.AccountsFixtures

  alias Zahlungs.{Accounts, Encryption, Repo}
  alias Zahlungs.Accounts.{LoginPruner, Mfa, UserRecoveryCode, UserToken, UserTotp}

  @code ~r/^[2-9A-HJKMNP-Z]{5}-[2-9A-HJKMNP-Z]{5}$/

  defp admin_fixture do
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    admin
  end

  defp now, do: System.os_time(:second)

  defp ago(seconds),
    do: NaiveDateTime.utc_now() |> NaiveDateTime.add(-seconds) |> NaiveDateTime.truncate(:second)

  defp store_secret(user, value) do
    Repo.update_all(from(t in UserTotp, where: t.user_id == ^user.id),
      set: [secret: value, last_used_step: nil]
    )
  end

  defp on?(user), do: Repo.reload!(user, skip_org_id: true).mfa_enabled_at != nil

  describe "verify/3 with an authenticator's code" do
    test "takes the codes of RFC 6238" do
      %{user: user} = mfa_fixture(admin_fixture())
      store_secret(user, Encryption.encrypt("12345678901234567890", "mfa secret"))

      for {time, code} <- [
            {59, "287082"},
            {1_111_111_109, "081804"},
            {1_234_567_890, "005924"},
            {2_000_000_000, "279037"}
          ],
          do: assert(Mfa.verify(user, code, time) == {:ok, :totp})
    end

    test "takes the step before and after, no further" do
      now = now()

      for {offset, expected} <- [
            {-60, {:error, :invalid}},
            {-30, {:ok, :totp}},
            {0, {:ok, :totp}},
            {30, {:ok, :totp}},
            {60, {:error, :invalid}}
          ] do
        %{user: user, secret: secret} = mfa_fixture(admin_fixture())
        assert Mfa.verify(user, totp(secret, now + offset), now) == expected
      end
    end

    test "takes a code once, and none older than the last" do
      %{user: user, secret: secret} = mfa_fixture(admin_fixture())
      now = now()

      assert Mfa.verify(user, totp(secret, now), now) == {:ok, :totp}
      assert Mfa.verify(user, totp(secret, now), now) == {:error, :reused}
      assert Mfa.verify(user, totp(secret, now - 30), now) == {:error, :reused}
      assert Mfa.verify(user, totp(secret, now + 30), now) == {:ok, :totp}
    end

    test "the code that turned it on doesn't log in; the next one does" do
      admin = admin_fixture()
      session = Accounts.generate_user_session_token(admin)
      {:ok, secret} = Mfa.start_setup(admin)
      now = now()
      {:ok, _codes, []} = Mfa.enable(admin, totp(secret, now), session, now)

      assert Mfa.verify(admin, totp(secret, now), now) == {:error, :reused}
      assert Mfa.verify(admin, totp(secret, now + 30), now + 30) == {:ok, :totp}
    end

    test "ignores spaces; anything else is just wrong" do
      %{user: user, secret: secret} = mfa_fixture(admin_fixture())
      <<first::binary-3, last::binary-3>> = totp(secret)

      for bad <- [nil, %{}, ["1"], "", "12345", "١٢٣٤٥٦"] do
        assert {:error, reason} = Mfa.verify(user, bad)
        assert reason in [:invalid, :invalid_recovery]
      end

      assert Mfa.verify(user, " #{first} #{last} ") == {:ok, :totp}
    end

    test "never passes when the secret can't be read" do
      %{user: user, secret: secret, codes: [code | _]} = mfa_fixture(admin_fixture())
      store_secret(user, "x")

      log =
        capture_log(fn ->
          assert Mfa.verify(user, totp(secret)) == {:error, :unreadable}
          # A changed SECRET_KEY_BASE voids these as well: not "wrong code".
          assert Mfa.verify(user, code) == {:error, :unreadable}
        end)

      assert log =~ "#{user.id}"
    end

    test "a user without it has nothing to verify" do
      admin = admin_fixture()
      assert Mfa.verify(admin, "123456") == {:error, :not_enabled}

      {:ok, secret} = Mfa.start_setup(admin)
      assert Mfa.verify(admin, totp(secret)) == {:error, :not_enabled}
    end
  end

  describe "recovery codes" do
    test "ten different ones, each good once, for their owner" do
      %{user: user, codes: codes} = mfa_fixture(admin_fixture())
      %{codes: [others | _]} = mfa_fixture(admin_fixture())

      assert length(Enum.uniq(codes)) == 10
      for code <- codes, do: assert(code =~ @code)

      [first | _] = codes
      typed = first |> String.downcase() |> String.replace("-", "")
      assert Mfa.verify(user, typed) == {:ok, {:recovery, 9}}
      assert Mfa.verify(user, first) == {:error, :invalid_recovery}
      assert Mfa.verify(user, others) == {:error, :invalid_recovery}
      assert Mfa.recovery_codes_left(user) == 9
    end

    test "new ones replace the old" do
      %{user: user, codes: [old | _]} = mfa_fixture(admin_fixture())
      {:ok, [new | _] = codes} = Mfa.replace_recovery_codes(user)

      assert length(codes) == 10
      assert Mfa.verify(user, old) == {:error, :invalid_recovery}
      assert Mfa.verify(user, new) == {:ok, {:recovery, 9}}
      assert Mfa.replace_recovery_codes(admin_fixture()) == {:error, :not_enabled}
    end
  end

  describe "setting it up" do
    test "stays off until the code is right" do
      admin = admin_fixture()
      session = Accounts.generate_user_session_token(admin)
      {:ok, secret} = Mfa.start_setup(admin)

      assert Mfa.pending_setup(admin) == {:ok, secret}
      wrong = if totp(secret) == "000000", do: "000001", else: "000000"
      assert Mfa.enable(admin, wrong, session) == {:error, :invalid}
      refute on?(admin)

      assert {:ok, [_ | _], []} = Mfa.enable(admin, totp(secret), session)
      assert on?(admin)
      assert Mfa.pending_setup(admin) == {:error, :no_setup}
    end

    test "has ten minutes" do
      admin = admin_fixture()
      session = Accounts.generate_user_session_token(admin)
      {:ok, secret} = Mfa.start_setup(admin)
      late = now() + 602

      assert Mfa.pending_setup(admin, late) == {:error, :no_setup}
      assert Mfa.enable(admin, totp(secret, late), session, late) == {:error, :no_setup}
      refute on?(admin)
    end

    test "started again, the first secret's code is wrong" do
      admin = admin_fixture()
      session = Accounts.generate_user_session_token(admin)
      {:ok, first} = Mfa.start_setup(admin)
      {:ok, second} = Mfa.start_setup(admin)

      refute first == second
      assert Mfa.enable(admin, totp(first), session) == {:error, :invalid}
      refute on?(admin)
      assert {:ok, _, _} = Mfa.enable(admin, totp(second), session)
    end

    test "isn't offered to a cashier, whatever the struct says" do
      cashier = user_fixture()

      assert Mfa.offered?(admin_fixture())
      assert Mfa.offered?(superadmin_fixture())
      refute Mfa.offered?(cashier)
      assert Mfa.start_setup(%{cashier | role: "admin"}) == {:error, :not_offered}

      admin = admin_fixture()
      session = Accounts.generate_user_session_token(admin)
      {:ok, secret} = Mfa.start_setup(admin)
      {:ok, _} = Accounts.set_user_role(admin, "cashier")
      assert Mfa.enable(admin, totp(secret), session) == {:error, :not_offered}
    end

    test "changes nothing when it is on already" do
      admin = admin_fixture()
      %{user: user, codes: [code | _]} = mfa_fixture(admin)
      session = Accounts.generate_user_session_token(user, mfa: true)

      # A page opened before it was turned on still holds the old struct.
      assert Mfa.start_setup(admin) == {:error, :already_enabled}
      assert Mfa.enable(admin, "123456", session) == {:error, :already_enabled}
      assert Mfa.verify(user, code) == {:ok, {:recovery, 9}}
    end

    test "ends the user's other sessions and keeps this one" do
      admin = admin_fixture()
      [mine, other] = for _ <- 1..2, do: Accounts.generate_user_session_token(admin)
      bystander = admin_fixture()
      theirs = Accounts.generate_user_session_token(bystander)
      {:ok, secret} = Mfa.start_setup(admin)

      assert Mfa.enable(admin, totp(secret), theirs) == {:error, :no_setup}
      refute on?(admin)

      assert {:ok, _codes, [^other]} = Mfa.enable(admin, totp(secret), mine)
      assert Accounts.get_user_by_session_token(mine).id == admin.id
      refute Accounts.get_user_by_session_token(other)
      assert Accounts.get_user_by_session_token(theirs)
      assert Accounts.list_session_tokens(admin) == [mine]
    end
  end

  test "nothing readable is stored or inspected" do
    %{user: user, secret: secret, codes: codes} = mfa_fixture(admin_fixture())
    totp = Repo.get_by!(UserTotp, user_id: user.id)
    rows = Repo.all(from c in UserRecoveryCode, where: c.user_id == ^user.id)
    readable = [secret, Base.encode32(secret, padding: false) | codes]
    stored = [totp.secret | Enum.map(rows, & &1.code_hash)]

    for value <- stored, text <- readable, do: refute(String.contains?(value, text))
    assert inspect(totp) =~ "redacted" or not (inspect(totp) =~ "secret")
    refute inspect(totp) =~ inspect(totp.secret)
    refute inspect(hd(rows)) =~ inspect(hd(rows).code_hash)
  end

  describe "a login waiting for its code" do
    test "lasts five minutes and isn't stored as it is" do
      user = user_fixture()
      token = Mfa.start_login(user)

      assert Mfa.pending_login(token).id == user.id
      assert Mfa.pending_login(token, now() + 298).id == user.id
      refute Mfa.pending_login(token, now() + 302)
      for bad <- [nil, "", "?", %{}], do: refute(Mfa.pending_login(bad))

      row = Repo.get_by!(UserToken, user_id: user.id, context: "mfa_pending")
      refute row.token == token
      refute {:ok, row.token} == Base.url_decode64(token, padding: false)
    end

    test "becomes one session, once" do
      %{user: user} = mfa_fixture(admin_fixture())
      token = Mfa.start_login(user)

      refute Accounts.get_user_by_session_token(token)
      assert {:ok, session} = Mfa.finish_login(token)
      assert Accounts.get_user_by_session_token(session).id == user.id
      assert Mfa.finish_login(token) == :error
      refute Mfa.pending_login(token)
    end

    test "left behind, it is deleted once it is over; nothing else is" do
      user = user_fixture()
      kept = Accounts.generate_user_session_token(user)
      Mfa.start_login(user)
      old = ago(302)
      Repo.update_all(from(t in UserToken, where: t.user_id == ^user.id), set: [inserted_at: old])
      waiting = Mfa.start_login(user)

      assert Mfa.prune_logins() >= 1

      assert Mfa.pending_login(waiting).id == user.id
      assert Accounts.get_user_by_session_token(kept).id == user.id
      contexts = from t in UserToken, where: t.user_id == ^user.id, select: t.context
      assert Enum.sort(Repo.all(contexts)) == ["mfa_pending", "session"]
    end

    test "is deleted by the daily clean-up" do
      user = user_fixture()
      Mfa.start_login(user)
      mine = from t in UserToken, where: t.user_id == ^user.id
      Repo.update_all(mine, set: [inserted_at: ago(302)])

      assert {:noreply, nil} = LoginPruner.handle_info(:prune, nil)
      assert Repo.all(mine) == []
    end

    test "can be dropped" do
      token = Mfa.start_login(user_fixture())
      assert Mfa.cancel_login(token) == :ok
      assert Mfa.cancel_login(nil) == :ok
      assert Mfa.finish_login(token) == :error
    end

    test "ends with a changed password or a deactivated user" do
      new = %{password: "sandi baru yang panjang"}

      for change <- [
            &Accounts.update_user_password(&1, valid_user_password(), new),
            &Accounts.reset_user_password(&1, new),
            &Accounts.set_user_active(&1, false)
          ] do
        user = user_fixture()
        token = Mfa.start_login(user)
        {:ok, _} = change.(user)

        refute Mfa.pending_login(token)
        assert Mfa.finish_login(token) == :error
      end
    end

    test "isn't given to a user deactivated behind its back" do
      user = user_fixture()
      token = Mfa.start_login(user)
      user |> Ecto.Changeset.change(active: false) |> Repo.update!()

      refute Mfa.pending_login(token)
      assert Mfa.finish_login(token) == :error
    end
  end

  test "a session that didn't pass the code is refused, by the database's word" do
    admin = admin_fixture()
    before = Accounts.generate_user_session_token(admin)
    assert Accounts.get_user_by_session_token(before)

    %{user: user} = mfa_fixture(admin)
    refute Accounts.get_user_by_session_token(before)
    refute Accounts.get_user_by_session_token(Accounts.generate_user_session_token(user))
    refute Accounts.get_user_by_session_token(Mfa.start_login(user))

    passed = Accounts.generate_user_session_token(user, mfa: true)
    assert Accounts.get_user_by_session_token(passed).id == user.id
  end

  describe "disable/2, for an admin and for the operator" do
    test "leaves nothing of it, and the sessions" do
      for user <- [admin_fixture(), superadmin_fixture()] do
        %{user: user} = mfa_fixture(user)
        session = Accounts.generate_user_session_token(user, mfa: true)

        assert {:ok, %{mfa_enabled_at: nil}} = Mfa.disable(user)
        refute on?(user)
        refute Repo.get_by(UserTotp, user_id: user.id)
        assert Mfa.recovery_codes_left(user) == 0
        assert Accounts.get_user_by_session_token(session)
        assert Mfa.disable(user) == {:error, :not_enabled}
      end
    end

    test "ends every session when asked to" do
      %{user: user} = mfa_fixture(admin_fixture())
      Accounts.generate_user_session_token(user, mfa: true)
      Mfa.start_login(user)

      assert {:ok, _} = Mfa.disable(user, end_sessions: true)
      refute Repo.exists?(from t in UserToken, where: t.user_id == ^user.id)
    end
  end

  test "check_password/2 names the field that is wrong" do
    user = user_fixture()
    assert {:ok, %{id: id}} = Accounts.check_password(user, valid_user_password())
    assert id == user.id

    for wrong <- ["salah", nil, %{}] do
      assert {:error, changeset} = Accounts.check_password(user, wrong)
      assert Keyword.has_key?(changeset.errors, :current_password)
    end
  end
end
