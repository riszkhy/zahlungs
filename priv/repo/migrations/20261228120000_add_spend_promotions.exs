defmodule Zahlungs.Repo.Migrations.AddSpendPromotions do
  use Ecto.Migration

  # "Spend Rp 100.000, get Rp 10.000 off": two more kinds of promotion, for the
  # whole note. The sale keeps the discount, each of its items its share. Their
  # names don't fit in the 10 characters `kind` had.
  def up do
    alter table(:promotions) do
      modify :kind, :string, size: 20, null: false
      add :min_spend, :decimal, precision: 12, scale: 2
      add :max_discount, :decimal, precision: 12, scale: 2
    end

    alter table(:sales) do
      add :spend_discount, :decimal, precision: 12, scale: 2, null: false, default: 0
      add :promotion_id, references(:promotions, on_delete: :nilify_all)
      add :promotion_name, :string, size: 80
    end

    create index(:sales, [:promotion_id])

    alter table(:sale_items) do
      add :spend_discount, :decimal, precision: 12, scale: 2, null: false, default: 0
    end
  end

  # The version before doesn't know the kinds. The totals of the sales made with
  # them stay right, what the promotion took off is no longer told.
  def down do
    execute "UPDATE promotions SET active = 0, kind = 'amount' WHERE kind IN ('spend_amount', 'spend_percent')"

    alter table(:sale_items) do
      remove :spend_discount
    end

    alter table(:sales) do
      remove :promotion_id, references(:promotions, on_delete: :nilify_all)
      remove :promotion_name
      remove :spend_discount
    end

    alter table(:promotions) do
      modify :kind, :string, size: 10, null: false
      remove :min_spend
      remove :max_discount
    end
  end
end
