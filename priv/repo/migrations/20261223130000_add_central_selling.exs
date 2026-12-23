defmodule Zahlungs.Repo.Migrations.AddCentralSelling do
  use Ecto.Migration

  # Selling the platform operator's services against an organization's prepaid
  # balance (docs/superpowers/specs/2026-12-23-jual-layanan-pusat-design.md).
  # "own" everywhere is what there was before.
  def up do
    alter table(:organizations) do
      add :service_source, :string, size: 10, null: false, default: "own"
      add :service_source_at, :naive_datetime
      add :service_source_by_id, references(:users, on_delete: :nilify_all)
    end

    alter table(:service_products) do
      add :central_product_id, references(:central_service_products, on_delete: :restrict)
    end

    create unique_index(:service_products, [:organization_id, :central_product_id])

    alter table(:service_transactions) do
      add :source, :string, size: 10, null: false, default: "own"
      add :provider_cost, :decimal, precision: 15, scale: 2
      add :provider_note, :string, size: 255
      add :wallet_charged, :boolean, null: false, default: false
    end

    alter table(:service_inquiries) do
      add :source, :string, size: 10, null: false, default: "own"
    end

    # A central service has no deposit account.
    execute "ALTER TABLE service_transactions MODIFY deposit_account_id BIGINT UNSIGNED NULL"
    execute "ALTER TABLE service_inquiries MODIFY deposit_account_id BIGINT UNSIGNED NULL"

    alter table(:service_wallet_entries) do
      add :service_transaction_id, references(:service_transactions, on_delete: :restrict)
    end
  end

  # Fails, changing nothing of the services, once a central service exists.
  def down do
    execute "ALTER TABLE service_transactions MODIFY deposit_account_id BIGINT UNSIGNED NOT NULL"
    execute "ALTER TABLE service_inquiries MODIFY deposit_account_id BIGINT UNSIGNED NOT NULL"

    alter table(:service_wallet_entries) do
      remove :service_transaction_id, references(:service_transactions)
    end

    alter table(:service_inquiries) do
      remove :source
    end

    alter table(:service_transactions) do
      remove :source
      remove :provider_cost
      remove :provider_note
      remove :wallet_charged
    end

    drop unique_index(:service_products, [:organization_id, :central_product_id])

    alter table(:service_products) do
      remove :central_product_id, references(:central_service_products)
    end

    alter table(:organizations) do
      remove :service_source_by_id, references(:users)
      remove :service_source_at
      remove :service_source
    end
  end
end
