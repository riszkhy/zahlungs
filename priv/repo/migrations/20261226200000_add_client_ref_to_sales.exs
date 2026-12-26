defmodule Zahlungs.Repo.Migrations.AddClientRefToSales do
  use Ecto.Migration

  # The key of the cart a sale was made from: one cart, at most one sale. Null
  # for older sales, of which the unique index allows any number.
  def change do
    alter table(:sales) do
      add :client_ref, :string, size: 36
    end

    create unique_index(:sales, [:store_id, :client_ref])
  end
end
