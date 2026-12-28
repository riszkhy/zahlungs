defmodule Zahlungs.Sales.Sale do
  use Ecto.Schema
  import Ecto.Changeset

  # "credit" (piutang): amount_paid is the cash down payment, the rest is owed.
  @payment_methods ~w(cash qris card transfer credit)

  schema "sales" do
    field :code, :string
    field :payment_method, :string, default: "cash"
    # The cart's key (a UUID made by the cashier screen), unique per store.
    field :client_ref, :string
    # Set by the context for a transfer only, never from params.
    field :transfer_to, :string
    # From a table order (Zahlungs.TableOrders), never cast.
    field :table_number, :integer
    field :order_name, :string
    belongs_to :transfer_account, Zahlungs.TransferAccounts.Account
    field :subtotal, :decimal, default: Decimal.new(0)
    field :discount, :decimal, default: Decimal.new(0)
    field :tax, :decimal, default: Decimal.new(0)
    # What a minimum-spend promotion took off, which one, and its name (copied).
    # subtotal is already net of it; each item keeps its share.
    field :spend_discount, :decimal, default: Decimal.new(0)
    belongs_to :promotion, Zahlungs.Promotions.Promotion
    field :promotion_name, :string
    field :total, :decimal, default: Decimal.new(0)
    field :amount_paid, :decimal, default: Decimal.new(0)
    field :change_due, :decimal, default: Decimal.new(0)
    field :status, :string, default: "completed"
    field :returned_at, :naive_datetime
    field :voided_at, :naive_datetime
    field :void_reason, :string
    # Returned or voided after its shift was closed: still counts toward that
    # shift's (already reconciled) figures.
    field :adjusted_after_shift_close, :boolean, default: false
    # Credit sales only: when the rest is due (store-local date).
    field :due_date, :date

    belongs_to :user, Zahlungs.Accounts.User
    belongs_to :shift, Zahlungs.Shifts.Shift
    # Always the store of the shift the sale was recorded on.
    belongs_to :store, Zahlungs.Stores.Store
    belongs_to :voided_by, Zahlungs.Accounts.User
    # Credit sales only: who owes the rest.
    belongs_to :customer, Zahlungs.Customers.Customer
    has_many :items, Zahlungs.Sales.SaleItem
    # Its place in the barista's queue; none without a menu item.
    has_one :barista_order, Zahlungs.Barista.Order

    timestamps()
  end

  @doc "Returns the list of valid payment methods."
  def payment_methods, do: @payment_methods

  @doc false
  def changeset(sale, attrs) do
    sale
    |> cast(attrs, [
      :code,
      :user_id,
      :shift_id,
      :store_id,
      :subtotal,
      :discount,
      :tax,
      :total,
      :amount_paid,
      :change_due,
      :status,
      :payment_method,
      :customer_id,
      :due_date,
      :client_ref
    ])
    |> validate_required([
      :store_id,
      :subtotal,
      :total,
      :amount_paid,
      :change_due,
      :status,
      :payment_method
    ])
    |> validate_inclusion(:payment_method, @payment_methods)
    |> validate_number(:discount, greater_than_or_equal_to: 0)
    |> validate_number(:tax, greater_than_or_equal_to: 0)
    |> validate_number(:total, greater_than_or_equal_to: 0)
    |> unique_constraint(:code, name: :sales_store_id_code_index)
    |> unique_constraint(:client_ref, name: :sales_store_id_client_ref_index)
  end

  @doc "Changeset used only to set the human-readable code after the id is known."
  def code_changeset(sale, code) do
    sale
    |> cast(%{code: code}, [:code])
    |> validate_required([:code])
    |> unique_constraint(:code, name: :sales_store_id_code_index)
  end

  @doc "Marks a sale as returned/refunded."
  def return_changeset(sale, after_shift_close? \\ false) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    change(sale,
      status: "returned",
      returned_at: now,
      adjusted_after_shift_close: after_shift_close?
    )
  end

  @doc "Returns true if the sale has been returned/refunded."
  def returned?(%__MODULE__{status: "returned"}), do: true
  def returned?(%__MODULE__{}), do: false

  @doc "Marks a sale as voided (koreksi kesalahan input), recording who and why."
  def void_changeset(sale, user_id, reason, after_shift_close? \\ false) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    sale
    |> cast(%{void_reason: reason}, [:void_reason])
    |> validate_required([:void_reason], message: "alasan wajib diisi")
    |> validate_length(:void_reason, max: 255)
    |> put_change(:status, "void")
    |> put_change(:voided_at, now)
    |> put_change(:voided_by_id, user_id)
    |> put_change(:adjusted_after_shift_close, after_shift_close?)
  end

  @doc "Returns true if the sale has been voided."
  def voided?(%__MODULE__{status: "void"}), do: true
  def voided?(%__MODULE__{}), do: false
end
