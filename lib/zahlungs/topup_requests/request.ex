defmodule Zahlungs.TopupRequests.Request do
  @moduledoc """
  An organization's request to add to its service balance, with the proof of
  its transfer. `pending` until the operator decides (`approved`, `rejected`)
  or its admin takes it back (`cancelled`); then final. `amount` is what was
  asked: what was added is on `entry`. `transfer_to` is the operator's account
  as it was.
  """
  use Ecto.Schema
  import Ecto.Changeset

  schema "wallet_topup_requests" do
    field :amount, :decimal
    field :proof, :string
    field :note, :string
    field :transfer_to, :string
    field :status, :string, default: "pending"
    field :decided_at, :naive_datetime
    field :decision_note, :string

    belongs_to :organization, Zahlungs.Organizations.Organization
    belongs_to :requested_by, Zahlungs.Accounts.User
    belongs_to :decided_by, Zahlungs.Accounts.User
    belongs_to :entry, Zahlungs.ServiceWallets.Entry

    timestamps()
  end

  @doc "What the admin fills in; the amount follows the rules of a top-up."
  def changeset(attrs) do
    changeset =
      %__MODULE__{}
      |> cast(attrs, [:note])
      |> trimmed(:note)

    topup = Zahlungs.ServiceWallets.change_entry("topup", Map.take(attrs, ["amount"]))

    case topup.errors[:amount] do
      nil -> put_change(changeset, :amount, get_field(topup, :amount))
      {message, opts} -> add_error(changeset, :amount, message, opts)
    end
  end

  @doc "A decision: the new status, who made it, and its reason."
  def decision_changeset(request, status, user_id, reason) do
    request
    |> cast(%{decision_note: reason}, [:decision_note])
    |> trimmed(:decision_note)
    |> put_change(:status, status)
    |> put_change(:decided_by_id, user_id)
    |> put_change(:decided_at, NaiveDateTime.utc_now(:second))
  end

  defp trimmed(changeset, field) do
    changeset
    |> update_change(field, &(&1 && String.trim(&1)))
    |> validate_length(field, max: 200, message: "paling panjang 200 karakter")
  end
end
