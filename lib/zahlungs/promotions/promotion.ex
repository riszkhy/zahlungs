defmodule Zahlungs.Promotions.Promotion do
  use Ecto.Schema
  import Ecto.Changeset

  alias Zahlungs.Rupiah

  @spend_kinds ~w(spend_amount spend_percent)
  @kinds ~w(percent amount buy_get) ++ @spend_kinds

  # What only some kinds have; the others keep them empty.
  @terms ~w(buy_quantity free_quantity min_spend max_discount)a

  schema "promotions" do
    field :name, :string
    # "percent" (value 0-100), "amount" (rupiah off each unit), or "buy_get":
    # of every buy_quantity + free_quantity units the cheapest are free (value 0).
    # The spend kinds have no targets: value (rupiah, or a percent up to
    # max_discount) is off the whole note once it reaches min_spend.
    field :kind, :string, default: "percent"
    field :value, :decimal
    field :buy_quantity, :integer
    field :free_quantity, :integer
    field :min_spend, :decimal
    field :max_discount, :decimal
    # Store-local dates, both included.
    field :starts_on, :date
    field :ends_on, :date
    field :all_stores, :boolean, default: true
    field :active, :boolean, default: true

    # What the form edits; saved as targets and stores by Zahlungs.Promotions.
    field :product_ids, {:array, :integer}, virtual: true, default: []
    field :category_ids, {:array, :integer}, virtual: true, default: []
    field :store_ids, {:array, :integer}, virtual: true, default: []

    belongs_to :organization, Zahlungs.Organizations.Organization
    has_many :targets, Zahlungs.Promotions.PromotionTarget
    has_many :stores, Zahlungs.Promotions.PromotionStore

    timestamps()
  end

  def kinds, do: @kinds

  @doc "Whether the promotion (or a kind) is for a minimum spend, not for products."
  def spend?(%__MODULE__{kind: kind}), do: spend?(kind)
  def spend?(kind), do: kind in @spend_kinds

  @doc "What a promotion offers, as customers and cashiers read it; not for the kinds per product."
  def offer(%__MODULE__{kind: "buy_get"} = promotion),
    do: "Beli #{promotion.buy_quantity} gratis #{promotion.free_quantity}"

  def offer(%__MODULE__{kind: "spend_amount"} = promotion),
    do: "Belanja #{Rupiah.format(promotion.min_spend)} potong #{Rupiah.format(promotion.value)}"

  def offer(%__MODULE__{kind: "spend_percent", max_discount: most} = promotion) do
    percent =
      promotion.value
      |> Decimal.normalize()
      |> Decimal.to_string(:normal)
      |> String.replace(".", ",")

    offer = "Belanja #{Rupiah.format(promotion.min_spend)} potong #{percent}%"
    if most, do: "#{offer} (maks. #{Rupiah.format(most)})", else: offer
  end

  @doc false
  def changeset(promotion, attrs) do
    promotion
    |> cast(attrs, [
      :name,
      :kind,
      :starts_on,
      :ends_on,
      :all_stores,
      :active,
      :product_ids,
      :category_ids,
      :store_ids
    ])
    # An emptied name is nil.
    |> update_change(:name, &(&1 && String.trim(&1)))
    |> validate_required([:name, :kind, :starts_on, :ends_on])
    |> validate_length(:name, max: 80)
    |> validate_inclusion(:kind, @kinds)
    |> cast_terms(attrs)
    |> validate_dates()
    |> validate_targets()
    |> validate_stores()
    |> Zahlungs.Organizations.put_organization()
  end

  # What the kind needs is read and checked; what it doesn't is emptied, so
  # leftovers of another kind in the form are never kept.
  defp cast_terms(changeset, attrs) do
    case get_field(changeset, :kind) do
      "buy_get" ->
        changeset
        |> put_change(:value, Decimal.new(0))
        |> cast_only(attrs, [:buy_quantity, :free_quantity])
        |> validate_quantities()

      # No targets left, or a version of the app that doesn't know the kind
      # would take it off each of them.
      "spend_amount" ->
        changeset
        |> change(product_ids: [], category_ids: [])
        |> cast(attrs, [:value])
        |> cast_only(attrs, [:min_spend])
        |> validate_value("spend_amount")
        |> validate_whole(:value)
        |> validate_min_spend()
        |> validate_below_min_spend()

      "spend_percent" ->
        changeset
        |> change(product_ids: [], category_ids: [])
        |> cast(attrs, [:value])
        |> cast_only(attrs, [:min_spend, :max_discount])
        |> validate_value("spend_percent")
        |> validate_min_spend()
        |> validate_number(:max_discount,
          greater_than_or_equal_to: 1,
          less_than_or_equal_to: 1_000_000_000,
          message: "harus 1 sampai 1.000.000.000"
        )
        |> validate_whole(:max_discount)

      kind ->
        changeset
        |> cast(attrs, [:value])
        |> cast_only(attrs, [])
        |> validate_value(kind)
    end
  end

  defp cast_only(changeset, attrs, terms) do
    changeset
    |> change(Map.new(@terms -- terms, &{&1, nil}))
    |> cast(attrs, terms)
  end

  defp validate_min_spend(changeset) do
    changeset
    |> validate_required([:min_spend], message: "wajib diisi")
    |> validate_number(:min_spend,
      greater_than_or_equal_to: 1,
      less_than_or_equal_to: 1_000_000_000,
      message: "harus 1 sampai 1.000.000.000"
    )
    |> validate_whole(:min_spend)
  end

  # As much off as there is to spend is almost always the two swapped.
  defp validate_below_min_spend(changeset) do
    off = get_field(changeset, :value)
    min_spend = get_field(changeset, :min_spend)

    if off && min_spend && Decimal.positive?(min_spend) && not Decimal.lt?(off, min_spend),
      do: add_error(changeset, :value, "harus lebih kecil dari minimal belanja"),
      else: changeset
  end

  defp validate_whole(changeset, field) do
    validate_change(changeset, field, fn ^field, amount ->
      if Decimal.integer?(amount), do: [], else: [{field, "harus rupiah penuh"}]
    end)
  end

  defp validate_quantities(changeset) do
    changeset =
      changeset
      |> validate_required([:buy_quantity, :free_quantity], message: "wajib diisi")
      |> validate_number(:buy_quantity,
        greater_than_or_equal_to: 1,
        less_than_or_equal_to: 99,
        message: "harus 1 sampai 99"
      )
      |> validate_number(:free_quantity, greater_than_or_equal_to: 1, message: "minimal 1")

    buy = get_field(changeset, :buy_quantity)
    free = get_field(changeset, :free_quantity)

    # More free than bought is almost always the two swapped.
    if buy && free && free > buy,
      do: add_error(changeset, :free_quantity, "tidak boleh lebih banyak dari jumlah beli"),
      else: changeset
  end

  # With another kind the value is checked even when the promotion already had
  # it: 5000 rupiah isn't 5000 percent, and a buy X get Y has 0.
  defp validate_value(changeset, kind) do
    changeset = validate_required(changeset, [:value], message: "wajib diisi")

    changeset =
      if changed?(changeset, :kind),
        do: force_change(changeset, :value, get_field(changeset, :value)),
        else: changeset

    changeset =
      validate_number(changeset, :value, greater_than: 0, message: "harus lebih dari 0")

    if kind in ["percent", "spend_percent"],
      do:
        validate_number(changeset, :value,
          less_than_or_equal_to: 100,
          message: "paling banyak 100"
        ),
      else: changeset
  end

  defp validate_dates(changeset) do
    starts_on = get_field(changeset, :starts_on)
    ends_on = get_field(changeset, :ends_on)

    if starts_on && ends_on && Date.before?(ends_on, starts_on),
      do: add_error(changeset, :ends_on, "tidak boleh sebelum tanggal mulai"),
      else: changeset
  end

  defp validate_targets(changeset) do
    if not spend?(get_field(changeset, :kind)) and get_field(changeset, :product_ids) == [] and
         get_field(changeset, :category_ids) == [],
       do: add_error(changeset, :product_ids, "pilih minimal satu produk atau kategori"),
       else: changeset
  end

  defp validate_stores(changeset) do
    if get_field(changeset, :all_stores) == false and get_field(changeset, :store_ids) == [],
      do: add_error(changeset, :store_ids, "pilih minimal satu cabang"),
      else: changeset
  end
end
