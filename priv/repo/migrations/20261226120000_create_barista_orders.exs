defmodule Zahlungs.Repo.Migrations.CreateBaristaOrders do
  use Ecto.Migration

  def up do
    create table(:barista_orders) do
      add :store_id, references(:stores, on_delete: :delete_all), null: false
      add :sale_id, references(:sales, on_delete: :delete_all), null: false
      add :number, :integer, null: false
      add :day, :date, null: false
      add :status, :string, size: 8, null: false, default: "waiting"
      add :done_at, :naive_datetime
      add :done_by_id, references(:users, on_delete: :nilify_all)

      timestamps()
    end

    create unique_index(:barista_orders, [:sale_id])
    create index(:barista_orders, [:store_id, :status, :inserted_at])

    # The store is the primary key, not an index beside it: counting on then
    # locks that one row, where an index would lock the gap next to it and make
    # other stores' sales wait.
    create table(:barista_counters, primary_key: false) do
      add :store_id, references(:stores, on_delete: :delete_all), primary_key: true
      add :day, :date, null: false
      add :last, :integer, null: false
    end
  end

  # Not `change`: it would drop the indexes first, and MariaDB refuses while a
  # foreign key uses one.
  def down do
    drop table(:barista_counters)
    drop table(:barista_orders)
  end
end
