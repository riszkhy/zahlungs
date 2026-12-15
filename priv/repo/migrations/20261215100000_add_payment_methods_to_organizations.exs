defmodule Zahlungs.Repo.Migrations.AddPaymentMethodsToOrganizations do
  use Ecto.Migration

  # Which payment methods an organization takes besides cash. A new one starts
  # with cash only; those already here keep every method they could use before
  # (docs/superpowers/specs/2026-12-15-metode-pembayaran-design.md).
  def up do
    alter table(:organizations) do
      add :accepts_qris, :boolean, null: false, default: false
      add :accepts_card, :boolean, null: false, default: false
      add :accepts_transfer, :boolean, null: false, default: false
      add :accepts_credit, :boolean, null: false, default: false
    end

    flush()

    execute("""
    UPDATE organizations
    SET accepts_qris = TRUE, accepts_card = TRUE, accepts_transfer = TRUE, accepts_credit = TRUE
    """)
  end

  def down do
    alter table(:organizations) do
      remove :accepts_qris
      remove :accepts_card
      remove :accepts_transfer
      remove :accepts_credit
    end
  end
end
