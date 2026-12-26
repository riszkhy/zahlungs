defmodule Zahlungs.ServiceWallets.Wallet do
  @moduledoc """
  An organization's prepaid balance for services: one row, made with its first
  entry. `balance` is changed only by `Zahlungs.ServiceWallets`, together with
  an entry.
  """
  use Ecto.Schema

  schema "service_wallets" do
    field :balance, :decimal, default: Decimal.new(0)

    belongs_to :organization, Zahlungs.Organizations.Organization

    timestamps()
  end
end
