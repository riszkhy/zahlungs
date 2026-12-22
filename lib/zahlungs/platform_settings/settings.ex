defmodule Zahlungs.PlatformSettings.Settings do
  @moduledoc """
  The platform operator's settings: one row, id 1. The account organizations
  transfer to for their service balance is either complete or empty.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @primary_key {:id, :id, autogenerate: false}
  schema "platform_settings" do
    field :bank_name, :string, source: :topup_bank_name
    field :account_number, :string, source: :topup_account_number
    field :account_holder, :string, source: :topup_account_holder

    timestamps()
  end

  @fields [:bank_name, :account_number, :account_holder]

  @doc false
  def changeset(attrs) do
    changeset =
      %__MODULE__{id: 1}
      |> cast(attrs, @fields)
      |> update_change(:bank_name, &trim/1)
      |> update_change(:account_holder, &trim/1)
      |> update_change(:account_number, &(&1 && String.replace(&1, ~r/[\s-]/, "")))

    if Enum.all?(@fields, &(get_field(changeset, &1) in [nil, ""])) do
      Enum.reduce(@fields, changeset, &put_change(&2, &1, nil))
    else
      changeset
      |> validate_required(@fields, message: "harus diisi")
      |> validate_length(:bank_name, max: 50, message: "paling panjang 50 karakter")
      |> validate_length(:account_holder, max: 100, message: "paling panjang 100 karakter")
      |> validate_format(:account_number, ~r/^\d{5,20}$/, message: "harus 5-20 angka")
    end
  end

  defp trim(text), do: text && String.trim(text)
end
