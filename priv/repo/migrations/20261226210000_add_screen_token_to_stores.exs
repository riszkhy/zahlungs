defmodule Zahlungs.Repo.Migrations.AddScreenTokenToStores do
  use Ecto.Migration

  def change do
    alter table(:stores) do
      # The link of the customers' queue screen (Zahlungs.QueueScreen); null: none.
      add :screen_token, :string, size: 16
    end

    create unique_index(:stores, [:screen_token])
  end
end
