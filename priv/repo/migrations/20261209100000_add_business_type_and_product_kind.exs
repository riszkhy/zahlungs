defmodule Zahlungs.Repo.Migrations.AddBusinessTypeAndProductKind do
  use Ecto.Migration

  # Coffee shop mode, stage 1 (docs/superpowers/specs/2026-12-09-fnb-kedai-kopi-design.md).
  # Existing organizations are shops, existing stores follow their organization
  # (NULL), existing products are goods and every sold item took stock.
  def change do
    alter table(:organizations) do
      add :business_type, :string, size: 16, null: false, default: "retail"
    end

    alter table(:stores) do
      add :business_type, :string, size: 16, null: true
    end

    alter table(:products) do
      add :kind, :string, size: 16, null: false, default: "goods"
    end

    alter table(:sale_items) do
      add :stocked, :boolean, null: false, default: true
    end
  end
end
