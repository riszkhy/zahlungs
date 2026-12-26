defmodule Zahlungs.Accounts.User do
  use Ecto.Schema
  import Ecto.Changeset

  @roles ~w(admin cashier)

  schema "users" do
    field :name, :string
    field :email, :string
    field :password, :string, virtual: true, redact: true
    field :hashed_password, :string, redact: true
    field :confirmed_at, :naive_datetime
    field :role, :string, default: "cashier"
    field :active, :boolean, default: true
    # Two-step login is on (`Zahlungs.Accounts.Mfa`); nil = off.
    field :mfa_enabled_at, :naive_datetime

    # The store a cashier works in. Admins (the owner) may have none.
    belongs_to :store, Zahlungs.Stores.Store
    # nil only for the platform operator (role "superadmin").
    belongs_to :organization, Zahlungs.Organizations.Organization

    timestamps()
  end

  @doc "Returns the list of valid user roles."
  def roles, do: @roles

  @doc """
  A user changeset for registration.

  It is important to validate the length of both email and password.
  Otherwise databases may truncate the email without warnings, which
  could lead to unpredictable or insecure behaviour. Long passwords may
  also be very expensive to hash for certain algorithms.

  ## Options

    * `:hash_password` - Hashes the password so it can be stored securely
      in the database and ensures the password field is cleared to prevent
      leaks in the logs. If password hashing is not needed and clearing the
      password field is not desired (like when using this changeset for
      validations on a LiveView form), this option can be set to `false`.
      Defaults to `true`.
  """
  def registration_changeset(user, attrs, opts \\ []) do
    user
    |> cast(attrs, [:name, :email, :password])
    |> validate_name()
    |> validate_email()
    |> validate_password(opts)
  end

  defp validate_name(changeset) do
    validate_length(changeset, :name, max: 160)
  end

  defp validate_email(changeset) do
    changeset
    |> validate_required([:email])
    |> validate_format(:email, ~r/^[^\s]+@[^\s]+$/, message: "must have the @ sign and no spaces")
    |> validate_length(:email, max: 160)
    # One email, one account, across every organization.
    |> unsafe_validate_unique(:email, Zahlungs.Repo, repo_opts: [skip_org_id: true])
    |> unique_constraint(:email)
  end

  defp validate_password(changeset, opts) do
    changeset
    |> validate_required([:password])
    |> validate_length(:password, min: 12, max: 72)
    # |> validate_format(:password, ~r/[a-z]/, message: "at least one lower case character")
    # |> validate_format(:password, ~r/[A-Z]/, message: "at least one upper case character")
    # |> validate_format(:password, ~r/[!?@#$%^&*_0-9]/, message: "at least one digit or punctuation character")
    |> maybe_hash_password(opts)
  end

  defp maybe_hash_password(changeset, opts) do
    hash_password? = Keyword.get(opts, :hash_password, true)
    password = get_change(changeset, :password)

    if hash_password? && password && changeset.valid? do
      changeset
      |> put_change(:hashed_password, Pbkdf2.hash_pwd_salt(password))
      |> delete_change(:password)
    else
      changeset
    end
  end

  @doc """
  A user changeset for changing the display name.
  """
  def name_changeset(user, attrs) do
    user
    |> cast(attrs, [:name])
    |> validate_name()
  end

  @doc """
  A user changeset for changing the email.

  It requires the email to change otherwise an error is added.
  """
  def email_changeset(user, attrs) do
    user
    |> cast(attrs, [:email])
    |> validate_email()
    |> case do
      %{changes: %{email: _}} = changeset -> changeset
      %{} = changeset -> add_error(changeset, :email, "did not change")
    end
  end

  @doc """
  A user changeset for changing the password.

  ## Options

    * `:hash_password` - Hashes the password so it can be stored securely
      in the database and ensures the password field is cleared to prevent
      leaks in the logs. If password hashing is not needed and clearing the
      password field is not desired (like when using this changeset for
      validations on a LiveView form), this option can be set to `false`.
      Defaults to `true`.
  """
  def password_changeset(user, attrs, opts \\ []) do
    user
    |> cast(attrs, [:password])
    |> validate_confirmation(:password, message: "does not match password")
    |> validate_password(opts)
  end

  @doc """
  A user changeset for changing the role.

  Role is intentionally NOT part of `registration_changeset/3` so that public
  registration cannot escalate privileges; new users default to `"cashier"`.
  Use this changeset (admin-only) to promote/demote users.
  """
  def role_changeset(user, attrs) do
    user
    |> cast(attrs, [:role])
    |> validate_required([:role])
    |> validate_inclusion(:role, @roles)
  end

  @doc """
  Changeset for an admin creating a user: email + password + role in one go.

  Unlike `registration_changeset/3`, this DOES allow setting the role (it is
  only ever reached from the admin-only user-management context).
  """
  def admin_changeset(user, attrs, opts \\ []) do
    user
    |> registration_changeset(attrs, opts)
    |> cast(attrs, [:role, :store_id])
    |> validate_required([:role])
    |> validate_inclusion(:role, @roles)
    |> validate_cashier_store()
  end

  @doc "Changeset for an admin moving a user to another store (or none, for admins)."
  def store_changeset(user, attrs) do
    user
    |> cast(attrs, [:store_id])
    |> validate_cashier_store()
  end

  # A cashier always works in a store; only an admin may be without one.
  defp validate_cashier_store(changeset) do
    changeset =
      if get_field(changeset, :role) == "cashier",
        do: validate_required(changeset, [:store_id], message: "kasir harus punya toko"),
        else: changeset

    assoc_constraint(changeset, :store)
  end

  @doc """
  A changeset to activate/deactivate a user (admin-only). A deactivated user
  cannot log in and any existing session is invalidated (see
  `Accounts.set_user_active/2`).
  """
  def active_changeset(user, active) when is_boolean(active) do
    change(user, active: active)
  end

  @doc """
  Confirms the account by setting `confirmed_at`.
  """
  def confirm_changeset(user) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)
    change(user, confirmed_at: now)
  end

  @doc """
  Verifies the password.

  If there is no user or the user doesn't have a password, we call
  `Bcrypt.no_user_verify/0` to avoid timing attacks.
  """
  def valid_password?(%Zahlungs.Accounts.User{hashed_password: hashed_password}, password)
      when is_binary(hashed_password) and byte_size(password) > 0 do
    Pbkdf2.verify_pass(password, hashed_password)
  end

  def valid_password?(_, _) do
    Pbkdf2.no_user_verify()
    false
  end

  @doc """
  Validates the current password otherwise adds an error to the changeset.
  """
  def validate_current_password(changeset, password) do
    if valid_password?(changeset.data, password) do
      changeset
    else
      add_error(changeset, :current_password, "is not valid")
    end
  end
end
