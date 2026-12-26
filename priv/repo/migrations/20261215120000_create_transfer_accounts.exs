defmodule Zahlungs.Repo.Migrations.CreateTransferAccounts do
  use Ecto.Migration

  # The bank accounts customers transfer to, and on each transfer the one it
  # went to (docs/superpowers/specs/2026-12-15-rekening-transfer-design.md).
  def change do
    create table(:transfer_accounts) do
      add :organization_id, references(:organizations, on_delete: :delete_all), null: false
      add :bank_name, :string, size: 50, null: false
      add :account_number, :string, size: 20, null: false
      add :account_holder, :string, size: 100, null: false
      add :active, :boolean, null: false, default: true

      timestamps()
    end

    create unique_index(:transfer_accounts, [:organization_id, :bank_name, :account_number])

    for table <- [:sales, :customer_payments, :service_transactions] do
      alter table(table) do
        add :transfer_account_id, references(:transfer_accounts, on_delete: :nilify_all)
        add :transfer_to, :string, size: 200
      end
    end
  end
end
