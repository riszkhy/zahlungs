defmodule Zahlungs.ServiceWallets.Entry do
  @moduledoc """
  One change of an organization's service balance: a `topup`, a
  `correction` with its reason, or a central service's cost: `service` when it
  is cut, `service_return` when it comes back. `amount` is signed, `balance_after` is the
  balance it left. Never updated or deleted: a mistake is put right by a
  correction. The organization, kind, `balance_after` and recorder are set by
  `Zahlungs.ServiceWallets`.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @max_amount 1_000_000_000

  schema "service_wallet_entries" do
    field :kind, :string
    field :amount, :decimal
    field :balance_after, :decimal
    field :note, :string

    belongs_to :organization, Zahlungs.Organizations.Organization
    belongs_to :recorded_by, Zahlungs.Accounts.User
    belongs_to :service_transaction, Zahlungs.Services.Transaction

    timestamps()
  end

  @doc "A top-up: whole rupiah, from 1; the note is optional."
  def changeset("topup", attrs) do
    "topup"
    |> base(attrs)
    |> validate_number(:amount, greater_than: 0, message: "harus lebih dari 0")
  end

  # Any whole rupiah but zero, either way, with the reason.
  def changeset("correction", attrs) do
    "correction"
    |> base(attrs)
    |> validate_required([:note], message: "isi alasan koreksi")
    |> validate_number(:amount, not_equal_to: 0, message: "tidak boleh 0")
  end

  defp base(kind, attrs) do
    %__MODULE__{kind: kind}
    |> cast(attrs, [:amount, :note], message: fn _field, _meta -> "harus angka" end)
    |> update_change(:note, &(&1 && String.trim(&1)))
    |> validate_required([:amount], message: "isi jumlahnya")
    |> validate_change(:amount, &whole_and_within_limit/2)
    |> validate_length(:note, max: 255, message: "paling panjang 255 karakter")
  end

  defp whole_and_within_limit(:amount, amount) do
    cond do
      Decimal.gt?(Decimal.abs(amount), @max_amount) -> [amount: "paling banyak Rp 1.000.000.000"]
      not Decimal.integer?(amount) -> [amount: "harus rupiah bulat, tanpa sen"]
      true -> []
    end
  end
end
