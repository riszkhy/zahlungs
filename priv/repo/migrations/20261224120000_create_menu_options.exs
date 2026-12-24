defmodule Zahlungs.Repo.Migrations.CreateMenuOptions do
  use Ecto.Migration

  # up and down apart: MariaDB won't drop an index a foreign key uses, which is
  # what reversing `change` would try first.
  def up do
    create table(:option_groups) do
      add :organization_id, references(:organizations, on_delete: :delete_all), null: false
      add :name, :string, size: 40, null: false
      add :kind, :string, size: 10, null: false, default: "one"
      add :position, :integer, null: false, default: 0

      timestamps()
    end

    create unique_index(:option_groups, [:organization_id, :name])

    # Names are unique in their group, checked for the whole list when it is
    # saved: an index would refuse two options swapping names.
    create table(:options) do
      add :option_group_id, references(:option_groups, on_delete: :delete_all), null: false
      add :name, :string, size: 40, null: false
      add :price, :decimal, precision: 15, scale: 2, null: false, default: 0
      add :cost, :decimal, precision: 15, scale: 2, null: false, default: 0
      add :preselected, :boolean, null: false, default: false
      add :available, :boolean, null: false, default: true
      add :position, :integer, null: false, default: 0

      timestamps()
    end

    create table(:product_option_groups) do
      add :product_id, references(:products, on_delete: :delete_all), null: false
      add :option_group_id, references(:option_groups, on_delete: :delete_all), null: false
    end

    create unique_index(:product_option_groups, [:product_id, :option_group_id])

    # What was chosen, copied when sold or held. No foreign key: a sale must not
    # fail, nor a held cart lose a line's words, over an option just deleted.
    create table(:sale_item_options) do
      add :sale_item_id, references(:sale_items, on_delete: :delete_all), null: false
      add :option_id, :bigint, null: false
      add :group_name, :string, size: 40, null: false
      add :name, :string, size: 40, null: false
      add :price, :decimal, precision: 15, scale: 2, null: false, default: 0
      add :cost, :decimal, precision: 15, scale: 2, null: false, default: 0
    end

    create table(:held_cart_item_options) do
      add :held_cart_item_id, references(:held_cart_items, on_delete: :delete_all), null: false
      add :option_id, :bigint, null: false
      add :group_name, :string, size: 40, null: false
      add :name, :string, size: 40, null: false
    end

    alter table(:sale_items) do
      add :note, :string, size: 100
    end

    alter table(:held_cart_items) do
      add :note, :string, size: 100
    end
  end

  def down do
    alter table(:held_cart_items) do
      remove :note
    end

    alter table(:sale_items) do
      remove :note
    end

    drop table(:held_cart_item_options)
    drop table(:sale_item_options)
    drop table(:product_option_groups)
    drop table(:options)
    drop table(:option_groups)
  end
end
