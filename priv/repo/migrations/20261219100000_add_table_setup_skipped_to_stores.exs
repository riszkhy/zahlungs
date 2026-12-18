defmodule Zahlungs.Repo.Migrations.AddTableSetupSkippedToStores do
  use Ecto.Migration

  def change do
    alter table(:stores) do
      add :table_setup_skipped, :boolean, null: false, default: false
    end
  end
end
