defmodule Zahlungs.Repo.Migrations.CreateMfa do
  use Ecto.Migration

  # Two-step login. A user's row belongs to that user, not to an organization:
  # it is read before anyone is signed in.
  def up do
    alter table(:users) do
      add :mfa_enabled_at, :naive_datetime
    end

    alter table(:users_tokens) do
      add :mfa_at, :naive_datetime
    end

    create table(:user_totps) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :secret, :binary, null: false
      add :last_used_step, :bigint
      timestamps()
    end

    create unique_index(:user_totps, [:user_id])

    create table(:user_recovery_codes) do
      add :user_id, references(:users, on_delete: :delete_all), null: false
      add :code_hash, :binary, size: 32, null: false
      add :used_at, :naive_datetime
      timestamps(updated_at: false)
    end

    create unique_index(:user_recovery_codes, [:user_id, :code_hash])
  end

  # Whole tables: MariaDB won't drop an index its foreign key uses.
  def down do
    drop table(:user_recovery_codes)
    drop table(:user_totps)

    alter table(:users_tokens) do
      remove :mfa_at
    end

    alter table(:users) do
      remove :mfa_enabled_at
    end
  end
end
