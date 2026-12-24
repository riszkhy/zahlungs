defmodule Zahlungs.MenuOptions.Option do
  @moduledoc """
  One choice of an option group ("Besar"): what it adds to the menu item's
  price and cost, and whether it can be had now.
  """
  use Ecto.Schema
  import Ecto.Changeset

  @max_amount 10_000_000

  schema "options" do
    field :name, :string
    field :price, :decimal, default: Decimal.new(0)
    field :cost, :decimal, default: Decimal.new(0)
    # Chosen when the popup opens; at most one, only in a "one" group.
    field :preselected, :boolean, default: false
    # false = sold out for now (Habis), in every store.
    field :available, :boolean, default: true
    field :position, :integer, default: 0

    belongs_to :group, Zahlungs.MenuOptions.Group, foreign_key: :option_group_id

    timestamps()
  end

  @doc false
  def changeset(option, attrs, position, kind) do
    option
    |> cast(attrs, [:name, :price, :cost, :preselected, :available])
    |> update_change(:name, &trim/1)
    |> validate_required([:name], message: "isi namanya")
    |> validate_length(:name, max: 40, message: "paling panjang 40 huruf")
    |> amount(:price)
    |> amount(:cost)
    |> preselected(kind)
    |> put_change(:position, position)
  end

  # Blank is 0.
  defp amount(changeset, field) do
    changeset =
      if get_field(changeset, field),
        do: changeset,
        else: put_change(changeset, field, Decimal.new(0))

    changeset
    |> validate_number(field,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: @max_amount,
      message: "harus 0 sampai 10.000.000"
    )
    |> validate_change(field, fn field, amount ->
      if Decimal.integer?(amount), do: [], else: [{field, "harus rupiah bulat, tanpa sen"}]
    end)
  end

  # Nothing is added to a price without somebody choosing it.
  defp preselected(changeset, "many"), do: put_change(changeset, :preselected, false)

  defp preselected(changeset, _kind) do
    if get_field(changeset, :preselected) and Decimal.gt?(get_field(changeset, :price), 0),
      do: add_error(changeset, :preselected, "pilihan bawaan harus tanpa harga tambahan"),
      else: changeset
  end

  defp trim(nil), do: nil
  defp trim(name), do: String.trim(name)
end
