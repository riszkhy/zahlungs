defmodule Zahlungs.Accounts.UserRecoveryCode do
  @moduledoc "One of a user's one-time recovery codes, as a keyed hash (`Zahlungs.Accounts.Mfa`)."
  use Ecto.Schema

  schema "user_recovery_codes" do
    field :code_hash, :binary, redact: true
    field :used_at, :naive_datetime
    belongs_to :user, Zahlungs.Accounts.User

    timestamps(updated_at: false)
  end
end
