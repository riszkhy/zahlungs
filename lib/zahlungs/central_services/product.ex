defmodule Zahlungs.CentralServices.Product do
  @moduledoc """
  A service of the platform operator, for every organization: its cost at the
  provider and the operator's margin, which together make the price an
  organization pays (`Zahlungs.CentralServices.business_price/1`).

  For a bill (`tagihan`) `cost` is only a note of the provider's admin fee per
  month (the real one comes with the inquiry) and `margin_value` is the
  operator's fee per month, always in rupiah.
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias Zahlungs.Services

  # Far above any service; keeps a typing slip within the column.
  @max_amount 1_000_000_000

  schema "central_service_products" do
    field :name, :string
    field :category, :string
    field :operator, :string
    field :provider_code, :string
    field :provider_check_code, :string
    field :owner_check, :boolean, default: true
    field :ask_months, :boolean, default: false
    field :cost, :decimal, default: Decimal.new(0)
    field :margin_type, :string, default: "amount"
    field :margin_value, :decimal, default: Decimal.new(0)
    field :price_rounding, :integer, default: 0
    field :provider_price, :decimal
    field :provider_status, :string
    field :provider_checked_at, :naive_datetime
    field :active, :boolean, default: true

    timestamps()
  end

  @fields ~w(name category operator provider_code provider_check_code owner_check ask_months
             cost margin_type margin_value price_rounding active)a

  def bill?(%__MODULE__{category: category}), do: category == "tagihan"

  @doc false
  def changeset(product, attrs) do
    product
    |> cast(attrs, @fields, message: fn _field, _meta -> "tidak valid" end)
    |> update_change(:name, &trim/1)
    |> update_change(:provider_code, &trim/1)
    |> validate_required(
      [:name, :category, :provider_code, :cost, :margin_type, :margin_value, :price_rounding],
      message: "wajib diisi"
    )
    |> validate_length(:name, max: 160, message: "paling banyak 160 huruf")
    |> validate_length(:provider_code, max: 60, message: "paling banyak 60 huruf")
    |> validate_length(:provider_check_code, max: 60, message: "paling banyak 60 huruf")
    |> validate_inclusion(:category, Services.Product.categories(), message: "tidak dikenal")
    |> validate_inclusion(:operator, Services.Brand.keys(), message: "tidak dikenal")
    |> validate_inclusion(:price_rounding, Services.Product.price_roundings(),
      message: "tidak dikenal"
    )
    |> fit_category()
    |> validate_inclusion(:margin_type, Services.Product.margin_types(), message: "tidak dikenal")
    |> validate_cost()
    |> validate_margin()
    |> require_margin(attrs)
    |> forget_provider_answer()
    |> unique_constraint(:provider_code, message: "sudah ada di daftar")
  end

  defp trim(nil), do: nil
  defp trim(text), do: String.trim(text)

  # Only what the category uses stays on the product.
  defp fit_category(changeset) do
    category = get_field(changeset, :category)

    changeset
    |> put_unless(category in ~w(pulsa paket_data), operator: nil)
    |> put_unless(category == "token_pln", provider_check_code: nil, owner_check: true)
    |> put_unless(category == "tagihan", ask_months: false)
    |> put_unless(category != "tagihan", margin_type: "amount")
  end

  defp put_unless(changeset, true, _values), do: changeset
  defp put_unless(changeset, false, values), do: change(changeset, values)

  # A bill's admin fee may be 0; anything else costs something. On the field,
  # not the change: a cost of 0 is the default and so no change.
  defp validate_cost(changeset) do
    cost = get_field(changeset, :cost)
    bill? = get_field(changeset, :category) == "tagihan"

    cond do
      is_nil(cost) -> changeset
      Decimal.negative?(cost) -> add_error(changeset, :cost, "tidak boleh negatif")
      Decimal.gt?(cost, @max_amount) -> add_error(changeset, :cost, "terlalu besar")
      not bill? and Decimal.equal?(cost, 0) -> add_error(changeset, :cost, "harus lebih dari 0")
      true -> changeset
    end
  end

  defp validate_margin(changeset) do
    {max, message} =
      if get_field(changeset, :margin_type) == "percent",
        do: {100, "paling banyak 100%"},
        else: {@max_amount, "terlalu besar"}

    changeset
    |> validate_number(:margin_value,
      greater_than_or_equal_to: 0,
      message: "tidak boleh negatif"
    )
    |> validate_change(:margin_value, fn :margin_value, value ->
      # The column keeps two decimals and would round the rest unnoticed.
      if Decimal.equal?(Decimal.round(value, 2), value),
        do: [],
        else: [margin_value: "paling banyak 2 angka di belakang koma"]
    end)
    |> then(fn changeset ->
      value = get_field(changeset, :margin_value)

      if value && Decimal.gt?(value, max),
        do: add_error(changeset, :margin_value, message),
        else: changeset
    end)
  end

  # A blank one would be cast to the default, 0: sold at cost, unnoticed.
  defp require_margin(changeset, %{"margin_value" => value}) when is_binary(value) do
    if String.trim(value) == "",
      do: add_error(changeset, :margin_value, "wajib diisi"),
      else: changeset
  end

  defp require_margin(changeset, _attrs), do: changeset

  # What the provider said was about the old code.
  defp forget_provider_answer(changeset) do
    if changed?(changeset, :provider_code),
      do: change(changeset, provider_price: nil, provider_status: nil, provider_checked_at: nil),
      else: changeset
  end
end
