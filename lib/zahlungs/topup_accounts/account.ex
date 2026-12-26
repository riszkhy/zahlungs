defmodule Zahlungs.TopupAccounts.Account do
  @moduledoc "A bank account of the platform operator that organizations transfer to."
  use Ecto.Schema
  import Ecto.Changeset

  schema "topup_accounts" do
    field :bank_name, :string
    field :account_number, :string
    field :account_holder, :string
    field :active, :boolean, default: true

    timestamps()
  end

  @fields [:bank_name, :account_number, :account_holder]

  @doc false
  def changeset(account, attrs) do
    account
    |> cast(attrs, @fields)
    |> update_change(:bank_name, &trim/1)
    |> update_change(:account_holder, &trim/1)
    |> update_change(:account_number, &(&1 && String.replace(&1, ~r/[\s-]/, "")))
    |> validate_required(@fields, message: "harus diisi")
    |> validate_length(:bank_name, max: 50, message: "paling panjang 50 karakter")
    |> validate_length(:account_holder, max: 100, message: "paling panjang 100 karakter")
    |> validate_format(:account_number, ~r/^\d{5,20}$/, message: "harus 5-20 angka")
    |> unique_constraint(:account_number,
      name: :topup_accounts_bank_name_account_number_index,
      message: "sudah ada untuk bank ini"
    )
  end

  defp trim(text), do: text && String.trim(text)
end
