defmodule Zahlungs.Organizations.Organization do
  @moduledoc """
  An owner's account: the tenant. Its stores, users and catalog all carry its id.

  `status` is `pending` after sign-up, until the platform operator approves
  (`active`) or rejects (`rejected`) it; an active organization can be
  `suspended` and reactivated. Only an active organization's users can log in.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @statuses ~w(pending active suspended rejected)

  schema "organizations" do
    field :name, :string
    field :phone, :string
    field :status, :string, default: "pending"
    field :reviewed_at, :naive_datetime
    field :review_note, :string
    # Billing is manual: what the operator agreed with the owner.
    field :paid_until, :date
    field :billing_note, :string
    # The most a cashier may take off a sale by hand, in percent of its
    # subtotal; nil = no limit. Set by the organization's admin.
    field :max_cashier_discount_percent, :decimal
    # "retail" (Toko) or "coffee" (Kedai kopi); a store without its own type
    # follows this one (Stores.business_type/1).
    field :business_type, :string, default: "retail"
    # The payment methods taken besides cash, which is always on
    # (Organizations.payment_methods/1).
    field :accepts_qris, :boolean, default: false
    field :accepts_card, :boolean, default: false
    field :accepts_transfer, :boolean, default: false
    field :accepts_credit, :boolean, default: false

    # Whose services it sells: "own" (its deposit accounts) or "central" (the
    # platform operator's, against its prepaid balance); who switched it last,
    # and when. Only CentralServices.set_source/3 writes these.
    field :service_source, :string, default: "own"
    field :service_source_at, :naive_datetime
    belongs_to :service_source_by, Zahlungs.Accounts.User
    # Below this its admin is warned that the prepaid balance runs low; it
    # refuses no sale. 0 = only once the balance is gone.
    field :low_balance_limit, :decimal, default: Decimal.new(100_000)

    belongs_to :reviewed_by, Zahlungs.Accounts.User

    timestamps()
  end

  def statuses, do: @statuses

  @doc "Changeset for the limit on a cashier's manual discount (admin)."
  def discount_limit_changeset(organization, attrs) do
    organization
    |> cast(attrs, [:max_cashier_discount_percent])
    |> validate_number(:max_cashier_discount_percent,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 100
    )
  end

  @doc "Changeset for the balance below which the admin is warned: whole rupiah."
  def low_balance_limit_changeset(organization, attrs) do
    organization
    # A blank would otherwise become the default instead of being refused.
    |> cast(attrs, [:low_balance_limit],
      empty_values: [],
      message: fn _field, _meta -> "isi jumlahnya, atau 0" end
    )
    |> validate_required([:low_balance_limit], message: "isi jumlahnya, atau 0")
    |> validate_number(:low_balance_limit,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 1_000_000_000,
      message: "harus 0 sampai 1.000.000.000"
    )
    |> validate_change(:low_balance_limit, fn field, limit ->
      if Decimal.integer?(limit), do: [], else: [{field, "harus rupiah bulat, tanpa sen"}]
    end)
  end

  @business_types ["retail", "coffee"]

  @doc "Changeset for the organization's business type (admin)."
  def business_type_changeset(organization, attrs) do
    organization
    |> cast(attrs, [:business_type])
    |> validate_required([:business_type])
    |> validate_inclusion(:business_type, @business_types)
  end

  @doc "Changeset for the business details given at sign-up."
  def registration_changeset(organization, attrs) do
    organization
    |> cast(attrs, [:name, :phone, :business_type])
    |> validate_required([:name, :business_type])
    |> validate_inclusion(:business_type, @business_types)
    |> validate_length(:name, max: 160)
    |> validate_length(:phone, max: 40)
  end

  @doc "Changeset for a status change made by the platform operator."
  def review_changeset(organization, status, reviewer_id, note) do
    organization
    |> cast(%{review_note: note}, [:review_note])
    |> validate_length(:review_note, max: 255)
    |> put_change(:status, status)
    |> validate_inclusion(:status, @statuses)
    |> put_change(:reviewed_by_id, reviewer_id)
    |> put_change(:reviewed_at, NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second))
  end

  @doc "Changeset for the manual billing record."
  def billing_changeset(organization, attrs) do
    organization
    |> cast(attrs, [:paid_until, :billing_note])
    |> validate_length(:billing_note, max: 255)
  end
end
