defmodule Zahlungs.TransferAccounts.Account do
  @moduledoc "A bank account the organization's customers transfer to."
  use Ecto.Schema
  import Ecto.Changeset

  schema "transfer_accounts" do
    field :bank_name, :string
    field :account_number, :string
    field :account_holder, :string
    field :active, :boolean, default: true

    belongs_to :organization, Zahlungs.Organizations.Organization

    timestamps()
  end

  @doc false
  def changeset(account, attrs) do
    account
    |> cast(attrs, [:bank_name, :account_number, :account_holder])
    |> update_change(:bank_name, &String.trim/1)
    |> update_change(:account_holder, &String.trim/1)
    |> update_change(:account_number, &String.replace(&1, ~r/[\s-]/, ""))
    |> validate_required([:bank_name, :account_number, :account_holder])
    |> validate_length(:bank_name, max: 50)
    |> validate_length(:account_holder, max: 100)
    |> validate_format(:account_number, ~r/^\d{5,20}$/, message: "harus 5-20 angka")
    |> Zahlungs.Organizations.put_organization()
    |> unique_constraint(:account_number,
      name: :transfer_accounts_organization_id_bank_name_account_number_index,
      message: "sudah ada untuk bank ini"
    )
  end
end
