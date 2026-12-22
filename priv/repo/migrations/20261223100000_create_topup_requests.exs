defmodule Zahlungs.Repo.Migrations.CreateTopupRequests do
  use Ecto.Migration

  # An admin's requests to add to the organization's service balance, and the
  # platform operator's own settings: the account those transfers go to
  # (docs/superpowers/specs/2026-12-23-pengajuan-saldo-design.md).
  def change do
    create table(:wallet_topup_requests) do
      add :organization_id, references(:organizations, on_delete: :delete_all), null: false
      add :amount, :decimal, precision: 15, scale: 2, null: false
      add :proof, :string, size: 40, null: false
      add :note, :string, size: 200
      add :transfer_to, :string, size: 200, null: false
      add :status, :string, size: 20, null: false, default: "pending"
      add :requested_by_id, references(:users, on_delete: :nilify_all)
      add :decided_by_id, references(:users, on_delete: :nilify_all)
      add :decided_at, :naive_datetime
      add :decision_note, :string, size: 200
      add :entry_id, references(:service_wallet_entries, on_delete: :nilify_all)

      timestamps()
    end

    create index(:wallet_topup_requests, [:organization_id, :id])
    create index(:wallet_topup_requests, [:status, :id])
    create unique_index(:wallet_topup_requests, [:entry_id])

    # One row, id 1.
    create table(:platform_settings) do
      add :topup_bank_name, :string, size: 50
      add :topup_account_number, :string, size: 20
      add :topup_account_holder, :string, size: 100

      timestamps()
    end
  end
end
