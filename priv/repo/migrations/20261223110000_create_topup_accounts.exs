defmodule Zahlungs.Repo.Migrations.CreateTopupAccounts do
  use Ecto.Migration

  # The platform operator's accounts, any number of them, in place of the one
  # in platform_settings (which held nothing else): that one moves to the list
  # (docs/superpowers/specs/2026-12-23-pengajuan-saldo-design.md).
  def up do
    create table(:topup_accounts) do
      add :bank_name, :string, size: 50, null: false
      add :account_number, :string, size: 20, null: false
      add :account_holder, :string, size: 100, null: false
      add :active, :boolean, null: false, default: true

      timestamps()
    end

    create unique_index(:topup_accounts, [:bank_name, :account_number])

    execute("""
    INSERT INTO topup_accounts
      (bank_name, account_number, account_holder, active, inserted_at, updated_at)
    SELECT topup_bank_name, topup_account_number, topup_account_holder, 1, inserted_at, updated_at
    FROM platform_settings
    WHERE topup_account_number IS NOT NULL
    """)

    drop table(:platform_settings)
  end

  # Back to one account: the oldest active one.
  def down do
    create table(:platform_settings) do
      add :topup_bank_name, :string, size: 50
      add :topup_account_number, :string, size: 20
      add :topup_account_holder, :string, size: 100

      timestamps()
    end

    execute("""
    INSERT INTO platform_settings
      (id, topup_bank_name, topup_account_number, topup_account_holder, inserted_at, updated_at)
    SELECT 1, bank_name, account_number, account_holder, inserted_at, updated_at
    FROM topup_accounts WHERE active = 1 ORDER BY id LIMIT 1
    """)

    drop table(:topup_accounts)
  end
end
