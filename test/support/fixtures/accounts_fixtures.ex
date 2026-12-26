defmodule Zahlungs.AccountsFixtures do
  @moduledoc """
  This module defines test helpers for creating
  entities via the `Zahlungs.Accounts` context.
  """

  alias Zahlungs.Accounts.Mfa

  # Random too: `unique_integer/0` starts the same in every run, and tests that
  # really commit may run beside another `mix test` on the same database.
  def unique_user_email do
    random = Base.encode16(:crypto.strong_rand_bytes(4), case: :lower)
    "user#{System.unique_integer()}-#{random}@example.com"
  end

  def valid_user_password, do: "hello world!"

  def valid_user_attributes(attrs \\ %{}) do
    Enum.into(attrs, %{
      email: unique_user_email(),
      password: valid_user_password()
    })
  end

  @doc """
  A cashier in the test's default store. Pass `store_id:` for another store, or
  `store_id: nil` for a user without one.
  """
  def user_fixture(attrs \\ %{}) do
    Zahlungs.StoresFixtures.default_org()

    {store_id, attrs} =
      attrs
      |> Map.new()
      |> Map.pop_lazy(:store_id, fn -> Zahlungs.StoresFixtures.default_store().id end)

    {:ok, user} =
      attrs
      |> valid_user_attributes()
      |> Zahlungs.Accounts.register_user()

    if store_id do
      {:ok, user} = Zahlungs.Accounts.set_user_store(user, store_id)
      user
    else
      user
    end
  end

  @doc "The platform operator: belongs to no organization."
  def superadmin_fixture(attrs \\ %{}) do
    {:ok, user} =
      attrs
      |> valid_user_attributes()
      |> Zahlungs.Accounts.create_platform_admin()

    user
  end

  @doc """
  Turns two-step login on for `user`, two minutes ago: the present code is
  unused. No session is left from it.
  """
  def mfa_fixture(user) do
    then = System.os_time(:second) - 120
    session = Zahlungs.Accounts.generate_user_session_token(user)
    {:ok, secret} = Mfa.start_setup(user)
    {:ok, codes, _ended} = Mfa.enable(user, totp(secret, then), session, then)
    Zahlungs.Accounts.delete_session_token(session)

    %{user: Zahlungs.Repo.reload!(user, skip_org_id: true), secret: secret, codes: codes}
  end

  @doc "The code an authenticator app shows for `secret`."
  def totp(secret, now \\ System.os_time(:second)),
    do: NimbleTOTP.verification_code(secret, time: now)

  def extract_user_token(fun) do
    {:ok, captured_email} = fun.(&"[TOKEN]#{&1}[TOKEN]")
    [_, token | _] = String.split(captured_email.text_body, "[TOKEN]")
    token
  end
end
