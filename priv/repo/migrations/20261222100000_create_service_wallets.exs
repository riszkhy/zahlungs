defmodule Zahlungs.Repo.Migrations.CreateServiceWallets do
  use Ecto.Migration

  # What each organization has paid the platform operator in advance for
  # services, and every change to it
  # (docs/superpowers/specs/2026-12-22-saldo-usaha-design.md).
  def change do
    create table(:service_wallets) do
      add :organization_id, references(:organizations, on_delete: :delete_all), null: false
      add :balance, :decimal, precision: 15, scale: 2, null: false, default: 0

      timestamps()
    end

    create unique_index(:service_wallets, [:organization_id])

    create table(:service_wallet_entries) do
      add :organization_id, references(:organizations, on_delete: :delete_all), null: false
      add :kind, :string, size: 20, null: false
      add :amount, :decimal, precision: 15, scale: 2, null: false
      add :balance_after, :decimal, precision: 15, scale: 2, null: false
      add :note, :string, size: 255
      add :recorded_by_id, references(:users, on_delete: :nilify_all)

      timestamps()
    end

    create index(:service_wallet_entries, [:organization_id, :id])
  end
end
