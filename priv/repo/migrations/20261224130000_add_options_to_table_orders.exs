defmodule Zahlungs.Repo.Migrations.AddOptionsToTableOrders do
  use Ecto.Migration

  # What a customer chose from the QR page, and their note. `option_id` is a
  # plain number: an option deleted at that moment must not fail the order.
  def up do
    alter table(:table_order_items) do
      add :note, :string, size: 100
    end

    create table(:table_order_item_options) do
      add :table_order_item_id, references(:table_order_items, on_delete: :delete_all),
        null: false

      add :option_id, :bigint, null: false
      add :name, :string, size: 40, null: false
    end
  end

  def down do
    drop table(:table_order_item_options)

    alter table(:table_order_items) do
      remove :note
    end
  end
end
