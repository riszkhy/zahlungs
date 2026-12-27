defmodule Zahlungs.Repo.Migrations.AddDefaultMargin do
  use Ecto.Migration

  # The margin (rupiah) at which an organization on central services sells what
  # its admin hasn't set: the operator's, nil while there is none. An
  # organization's row says whether it follows that margin; those there are now
  # were all set by an admin.
  def change do
    alter table(:central_service_accounts) do
      add :default_margin, :decimal, precision: 15, scale: 2
    end

    alter table(:service_products) do
      add :default_margin, :boolean, null: false, default: false
    end
  end
end
