defmodule Zahlungs.Repo.Migrations.AddLowBalanceLimit do
  use Ecto.Migration

  # Below this an organization is warned that its prepaid balance runs low.
  def change do
    alter table(:organizations) do
      add :low_balance_limit, :decimal,
        precision: 15,
        scale: 2,
        null: false,
        default: 100_000
    end
  end
end
