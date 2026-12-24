defmodule Zahlungs.Repo.Migrations.AddProviderBalance do
  use Ecto.Migration

  # What the provider last said the platform operator's own balance is, and the
  # balance below which the operator is warned.
  def change do
    alter table(:central_service_accounts) do
      add :low_balance_limit, :decimal,
        precision: 15,
        scale: 2,
        null: false,
        default: 500_000

      add :balance, :decimal, precision: 15, scale: 2
      add :balance_checked_at, :naive_datetime
      add :balance_failing_since, :naive_datetime
      add :balance_error, :string, size: 255
    end
  end
end
