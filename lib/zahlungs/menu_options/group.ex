defmodule Zahlungs.MenuOptions.Group do
  @moduledoc """
  An option group ("Ukuran") of the organization, attached to any number of
  menu items: `"one"` (Pilih satu, exactly one of its options) or `"many"`
  (Boleh beberapa, none or more).
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias Zahlungs.MenuOptions.Option

  @kinds [{"Pilih satu", "one"}, {"Boleh beberapa", "many"}]
  @max_options 20

  schema "option_groups" do
    field :name, :string
    field :kind, :string, default: "one"
    field :position, :integer, default: 0

    # How many menu items it is attached to, and which (filled when asked for).
    field :menu_count, :integer, virtual: true, default: 0
    field :product_ids, {:array, :integer}, virtual: true, default: []

    belongs_to :organization, Zahlungs.Organizations.Organization

    has_many :options, Option,
      foreign_key: :option_group_id,
      preload_order: [asc: :position, asc: :id],
      on_replace: :delete

    timestamps()
  end

  @doc "The kinds, as `{label, value}`."
  def kinds, do: @kinds

  @doc false
  def changeset(group, attrs) do
    changeset =
      group
      |> cast(attrs, [:name, :kind])
      |> update_change(:name, &trim/1)
      |> validate_required([:name], message: "isi namanya")
      |> validate_length(:name, max: 40, message: "paling panjang 40 huruf")
      |> validate_inclusion(:kind, Enum.map(@kinds, &elem(&1, 1)))

    kind = get_field(changeset, :kind)

    changeset
    |> cast_assoc(:options,
      with: fn option, attrs, position -> Option.changeset(option, attrs, position, kind) end
    )
    |> check_count()
    |> check_together()
    |> Zahlungs.Organizations.put_organization()
    |> unique_constraint(:name,
      name: :option_groups_organization_id_name_index,
      message: "sudah ada"
    )
  end

  defp check_count(changeset) do
    case length(get_field(changeset, :options)) do
      0 -> add_error(changeset, :options, "isi minimal satu pilihan")
      n when n > @max_options -> add_error(changeset, :options, "paling banyak 20 pilihan")
      _ -> changeset
    end
  end

  # What the options must be among themselves: different names, one default.
  defp check_together(changeset) do
    case get_change(changeset, :options) do
      nil ->
        changeset

      options ->
        {options, _seen} =
          Enum.map_reduce(options, {MapSet.new(), false}, fn option, seen ->
            if option.action in [:replace, :delete], do: {option, seen}, else: check(option, seen)
          end)

        valid? = changeset.valid? and Enum.all?(options, & &1.valid?)
        %{changeset | changes: Map.put(changeset.changes, :options, options), valid?: valid?}
    end
  end

  defp check(option, {names, preselected?}) do
    name = option |> get_field(:name) |> to_string() |> String.downcase()
    this? = get_field(option, :preselected)

    option =
      if name != "" and name in names,
        do: add_error(option, :name, "sudah ada di grup ini"),
        else: option

    option =
      if this? and preselected?,
        do: add_error(option, :preselected, "hanya satu pilihan bawaan"),
        else: option

    {option, {MapSet.put(names, name), preselected? or this?}}
  end

  defp trim(nil), do: nil
  defp trim(name), do: String.trim(name)
end
