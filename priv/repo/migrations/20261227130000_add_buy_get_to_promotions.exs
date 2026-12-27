defmodule Zahlungs.Repo.Migrations.AddBuyGetToPromotions do
  use Ecto.Migration

  # "Buy X, get Y free": a third kind of promotion. Both columns stay empty for
  # the other kinds.
  def up do
    alter table(:promotions) do
      add :buy_quantity, :integer
      add :free_quantity, :integer
    end
  end

  # The version before doesn't know the kind and its cashier screen would crash
  # on it, so those promotions are turned off and become an "amount" of 0.
  def down do
    execute "UPDATE promotions SET active = 0, kind = 'amount' WHERE kind = 'buy_get'"

    alter table(:promotions) do
      remove :buy_quantity
      remove :free_quantity
    end
  end
end
