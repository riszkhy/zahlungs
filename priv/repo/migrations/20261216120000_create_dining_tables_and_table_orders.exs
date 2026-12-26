defmodule Zahlungs.Repo.Migrations.CreateDiningTablesAndTableOrders do
  use Ecto.Migration

  def change do
    alter table(:stores) do
      add :table_count, :integer, null: false, default: 0
    end

    create table(:dining_tables) do
      add :store_id, references(:stores, on_delete: :delete_all), null: false
      add :number, :integer, null: false
      add :token, :string, size: 32, null: false
      add :active, :boolean, null: false, default: true

      timestamps()
    end

    create unique_index(:dining_tables, [:store_id, :number])
    create unique_index(:dining_tables, [:token])

    create table(:table_orders) do
      add :store_id, references(:stores, on_delete: :delete_all), null: false
      add :dining_table_id, references(:dining_tables, on_delete: :delete_all), null: false
      add :table_number, :integer, null: false
      add :customer_name, :string, size: 40, null: false
      add :status, :string, size: 12, null: false, default: "new"
      add :taken_by_id, references(:users, on_delete: :nilify_all)
      add :taken_shift_id, references(:cashier_shifts, on_delete: :nilify_all)
      add :sale_id, references(:sales, on_delete: :nilify_all)
      add :cancel_reason, :string, size: 40

      timestamps()
    end

    create index(:table_orders, [:store_id, :status])
    create index(:table_orders, [:dining_table_id, :status])

    create table(:table_order_items) do
      add :table_order_id, references(:table_orders, on_delete: :delete_all), null: false
      add :product_id, references(:products, on_delete: :nilify_all)
      add :name, :string, null: false
      add :quantity, :integer, null: false
    end

    create index(:table_order_items, [:table_order_id])

    alter table(:sales) do
      add :table_number, :integer
      add :order_name, :string, size: 40
    end
  end
end
