defmodule Zahlungs.Accounts.UserTotp do
  @moduledoc """
  A user's authenticator secret, encrypted (`Zahlungs.Accounts.Mfa`). While the
  user's `mfa_enabled_at` is nil it is a setup that wasn't finished.
  """
  use Ecto.Schema

  schema "user_totps" do
    field :secret, :binary, redact: true
    # The 30-second step of the last code taken: no code counts twice.
    field :last_used_step, :integer
    belongs_to :user, Zahlungs.Accounts.User

    timestamps()
  end
end
