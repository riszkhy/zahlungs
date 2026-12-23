defmodule Zahlungs.Repo.Migrations.CreateCentralServices do
  use Ecto.Migration

  # The platform operator's own provider account and service products, for
  # every organization (docs/superpowers/specs/2026-12-23-layanan-pusat-design.md).
  def change do
    # One row, id 1.
    create table(:central_service_accounts) do
      add :provider, :string, size: 40, null: false
      add :credentials, :binary, null: false

      timestamps()
    end

    create table(:central_service_products) do
      add :name, :string, size: 160, null: false
      add :category, :string, size: 20, null: false
      add :operator, :string, size: 40
      add :provider_code, :string, size: 60, null: false
      add :provider_check_code, :string, size: 60
      add :owner_check, :boolean, null: false, default: true
      add :ask_months, :boolean, null: false, default: false
      add :cost, :decimal, precision: 15, scale: 2, null: false, default: 0
      add :margin_type, :string, size: 10, null: false, default: "amount"
      add :margin_value, :decimal, precision: 15, scale: 2, null: false, default: 0
      add :price_rounding, :integer, null: false, default: 0
      add :provider_price, :decimal, precision: 15, scale: 2
      add :provider_status, :string, size: 20
      add :provider_checked_at, :naive_datetime
      add :active, :boolean, null: false, default: true

      timestamps()
    end

    create unique_index(:central_service_products, [:provider_code])
    create index(:central_service_products, [:category, :name])
  end
end
