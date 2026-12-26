defmodule Zahlungs.MenuOptions do
  @moduledoc """
  What a customer can choose with a menu item: option groups ("Ukuran",
  "Gula", "Tambahan") owned by the organization, defined once by an admin and
  attached to any number of menu items.

  `fit/2` is the one rule for what a choice is worth and whether it still
  holds; the cashier screen, `Zahlungs.Sales`, `Zahlungs.HeldCarts` and table
  orders all ask it. A choice is a list of option ids; prices and costs always
  come from the database (`groups_for/1`).

  Only menu products have options. Changing groups is an admin's, by the role
  in the database.
  """

  import Ecto.Query, warn: false

  alias Zahlungs.Accounts.User
  alias Zahlungs.Catalog.Product
  alias Zahlungs.MenuOptions.{Group, ProductGroup}
  alias Zahlungs.Repo

  @max_groups 10
  @max_note 100

  ## Groups

  @doc "The organization's groups in their order, with options and `menu_count`."
  def list_groups do
    counts =
      from(p in Product,
        join: l in ProductGroup,
        on: l.product_id == p.id,
        where: p.kind == "menu" and is_nil(p.deleted_at),
        group_by: l.option_group_id,
        select: {l.option_group_id, count(l.id)}
      )
      |> Repo.all()
      |> Map.new()

    Group
    |> order_by([g], [g.position, g.id])
    |> preload(:options)
    |> Repo.all()
    |> Enum.map(&%{&1 | menu_count: Map.get(counts, &1.id, 0)})
  end

  @doc "Does the organization have any group?"
  def any_groups?, do: Repo.exists?(Group)

  @doc "A group of the organization with its options and `product_ids` (raises if not found)."
  def get_group!(id) do
    group = Group |> preload(:options) |> Repo.get!(id)
    ids = menu_ids(group.id)
    %{group | product_ids: ids, menu_count: length(ids)}
  end

  defp menu_ids(group_id) do
    Repo.all(
      from p in Product,
        join: l in ProductGroup,
        on: l.product_id == p.id,
        where: l.option_group_id == ^group_id and p.kind == "menu" and is_nil(p.deleted_at),
        order_by: p.id,
        select: p.id
    )
  end

  @doc """
  Adds a group (`%Group{}`) or writes over one. `attrs`: `name`, `kind`,
  `options` (`%{id, name, price, cost, preselected, available}` in their order;
  one left out is deleted) and `product_ids`, the menu items it is attached to
  (left out = as they are). The whole list is written under a lock on the
  group, so two admins never leave a mix.

  Returns `{:ok, group}`, `{:error, changeset}`, `{:error, :not_admin}` or
  `{:error, :not_found}`.
  """
  def save_group(%User{} = admin, %Group{id: id}, attrs) do
    as_admin(admin, fn -> Repo.transaction(fn -> write_group(id, attrs) end) end)
  end

  defp write_group(id, attrs) do
    with {:ok, group} <- lock_group(id),
         {:ok, group} <- group |> Group.changeset(attrs) |> Repo.insert_or_update(),
         :ok <- attach_menus(group, attrs[:product_ids]) do
      group
    else
      {:error, reason} -> Repo.rollback(reason)
    end
  end

  defp lock_group(nil) do
    last = Repo.aggregate(Group, :max, :position) || 0
    {:ok, %Group{position: last + 1, options: []}}
  end

  defp lock_group(id) do
    case Repo.one(from g in Group, where: g.id == ^id, lock: "FOR UPDATE") do
      nil -> {:error, :not_found}
      group -> {:ok, Repo.preload(group, :options)}
    end
  end

  # Only the organization's menu items; any other id is left out.
  defp attach_menus(_group, nil), do: :ok

  defp attach_menus(group, ids) do
    menus =
      Repo.all(
        from p in Product,
          left_join: l in ProductGroup,
          on: l.product_id == p.id and l.option_group_id != ^group.id,
          where: p.id in ^ids and p.kind == "menu" and is_nil(p.deleted_at),
          group_by: [p.id, p.name],
          order_by: p.name,
          select: {p.id, p.name, count(l.id)}
      )

    case Enum.find(menus, fn {_id, _name, others} -> others >= @max_groups end) do
      nil ->
        write_links(
          from(l in ProductGroup, where: l.option_group_id == ^group.id),
          for({id, _name, _others} <- menus, do: %{product_id: id, option_group_id: group.id})
        )

      {_id, name, _others} ->
        {:error,
         group
         |> Ecto.Changeset.change()
         |> Ecto.Changeset.add_error(:product_ids, "#{name} sudah punya #{@max_groups} grup")}
    end
  end

  @doc """
  Inside a product's save: the groups of `product` become `ids` (nil = as they
  are). Goods have none.
  """
  def attach(%Product{kind: "goods"} = product, _ids) do
    write_links(from(l in ProductGroup, where: l.product_id == ^product.id), [])
  end

  def attach(%Product{}, nil), do: :ok

  def attach(%Product{} = product, ids) do
    ids = Repo.all(from g in Group, where: g.id in ^ids, select: g.id)

    if length(ids) > @max_groups do
      {:error, "paling banyak #{@max_groups} grup"}
    else
      write_links(
        from(l in ProductGroup, where: l.product_id == ^product.id),
        Enum.map(ids, &%{product_id: product.id, option_group_id: &1})
      )
    end
  end

  # Makes the links `query` finds into `wanted`, touching only what differs: a
  # delete that finds nothing locks the gap, and two saves at once deadlock.
  defp write_links(query, wanted) do
    links = Repo.all(query)
    pairs = Enum.map(links, &Map.take(&1, [:product_id, :option_group_id]))

    gone =
      for link <- links,
          Map.take(link, [:product_id, :option_group_id]) not in wanted,
          do: link.id

    if gone != [], do: Repo.delete_all(from l in ProductGroup, where: l.id in ^gone)
    if wanted -- pairs != [], do: Repo.insert_all(ProductGroup, wanted -- pairs)
    :ok
  end

  @doc "Deletes a group with its options. What was sold keeps its own copy."
  def delete_group(%User{} = admin, id) do
    as_admin(admin, fn ->
      case Repo.delete_all(from g in Group, where: g.id == ^id) do
        {1, _} -> :ok
        {0, _} -> {:error, :not_found}
      end
    end)
  end

  @doc "Marks an option sold out (`false`) or available again, in every store."
  def set_available(%User{} = admin, option_id, available) when is_boolean(available) do
    as_admin(admin, fn ->
      # From the group, which the repo keeps to the organization.
      option =
        Repo.one(
          from g in Group, join: o in assoc(g, :options), where: o.id == ^option_id, select: o
        )

      write_available(option, available)
    end)
  end

  defp write_available(nil, _available), do: {:error, :not_found}

  defp write_available(option, available) do
    option |> Ecto.Changeset.change(available: available) |> Repo.update!()
    :ok
  end

  @doc "Moves a group one place `:up` or `:down`; the first and the last stay."
  def move_group(%User{} = admin, id, direction) when direction in [:up, :down] do
    with {:ok, _} <- as_admin(admin, fn -> reorder(id, direction) end), do: :ok
  end

  defp reorder(id, direction),
    do: Repo.transaction(fn -> write_order(id, direction) end)

  defp write_order(id, direction) do
    groups = Repo.all(from g in Group, order_by: [g.position, g.id], lock: "FOR UPDATE")

    case Enum.find_index(groups, &(&1.id == id)) do
      nil -> Repo.rollback(:not_found)
      index -> groups |> shift(index, direction) |> renumber()
    end
  end

  defp shift(groups, index, direction) do
    to = if direction == :up, do: max(index - 1, 0), else: index + 1
    {group, rest} = List.pop_at(groups, index)
    List.insert_at(rest, to, group)
  end

  defp renumber(groups) do
    for {group, position} <- Enum.with_index(groups, 1), group.position != position do
      group |> Ecto.Changeset.change(position: position) |> Repo.update!()
    end
  end

  ## Choosing

  @doc """
  The groups of these menu items, by product id, in their order and with every
  option, sold out or not. A product without groups has no key.
  """
  def groups_for([]), do: %{}

  def groups_for(product_ids) do
    links =
      Repo.all(
        from g in Group,
          join: l in ProductGroup,
          on: l.option_group_id == g.id,
          join: p in Product,
          on: p.id == l.product_id,
          where: l.product_id in ^product_ids and p.kind == "menu",
          order_by: [g.position, g.id],
          select: {l.product_id, g}
      )

    groups =
      links
      |> Enum.map(&elem(&1, 1))
      |> Enum.uniq_by(& &1.id)
      |> Repo.preload(:options)
      |> Map.new(&{&1.id, &1})

    Enum.group_by(links, &elem(&1, 0), fn {_product_id, group} -> groups[group.id] end)
  end

  @doc """
  The groups that apply, with only the options that can be had. One whose
  options are all sold out doesn't: its menu items can still be sold.
  """
  def offered(groups) do
    groups
    |> Enum.map(&%{&1 | options: Enum.filter(&1.options, fn o -> o.available end)})
    |> Enum.reject(&(&1.options == []))
  end

  @doc """
  What `option_ids` come to with a menu item's `groups`:

    * `options` - what holds, in order: `%{id, group, name, price, cost}`
    * `missing` - the names of the "Pilih satu" groups without one answer
    * `dropped?` - whether anything asked for doesn't hold (sold out, not of
      these groups, or two answers to one "Pilih satu")
  """
  def fit(groups, option_ids) do
    asked = Enum.uniq(option_ids)

    {options, missing} =
      groups
      |> offered()
      |> Enum.map_reduce([], fn group, missing ->
        chosen = Enum.filter(group.options, &(&1.id in asked))

        if group.kind == "one" and length(chosen) != 1,
          do: {[], [group.name | missing]},
          else: {Enum.map(chosen, &choice(group, &1)), missing}
      end)

    options = List.flatten(options)

    %{
      options: options,
      missing: Enum.reverse(missing),
      dropped?: asked -- Enum.map(options, & &1.id) != []
    }
  end

  defp choice(group, option) do
    Map.merge(Map.take(option, [:id, :name, :price, :cost]), %{group: group.name})
  end

  @doc "The options chosen before anybody touches the popup."
  def defaults(groups) do
    for group <- offered(groups), option <- group.options, option.preselected, do: option.id
  end

  @doc "What the choices add to the menu item's `:price` or `:cost`."
  def extra(choices, field) when field in [:price, :cost],
    do: Enum.reduce(choices, Decimal.new(0), &Decimal.add(&2, Map.fetch!(&1, field)))

  @doc "What the cheapest answer to every \"Pilih satu\" group adds to the price."
  def cheapest(groups) do
    for(%{kind: "one"} = group <- offered(groups), do: group |> prices() |> Enum.min(Decimal))
    |> Enum.reduce(Decimal.new(0), &Decimal.add/2)
  end

  @doc "Whether some choice costs more than `cheapest/1`."
  def dearer?(groups) do
    Enum.any?(offered(groups), fn group ->
      least = if group.kind == "one", do: group |> prices() |> Enum.min(Decimal), else: 0
      Enum.any?(prices(group), &Decimal.gt?(&1, least))
    end)
  end

  defp prices(group), do: Enum.map(group.options, & &1.price)

  @doc ~S'The choices as people read them: `"Besar, Extra shot"`.'
  def label(choices), do: Enum.map_join(choices, ", ", & &1.name)

  @doc "A line's note as it is kept: one line, trimmed, nil when blank."
  def clean_note(text) when is_binary(text) do
    case text |> String.replace(~r/\s+/u, " ") |> String.trim() do
      "" -> {:ok, nil}
      note -> if too_long?(note), do: {:error, :note_too_long}, else: {:ok, note}
    end
  end

  def clean_note(_text), do: {:ok, nil}

  # Characters as the database counts them: a letter may be made of several.
  defp too_long?(note),
    do: byte_size(note) > 4 * @max_note or length(String.codepoints(note)) > @max_note

  @doc "The longest note."
  def max_note, do: @max_note

  defp as_admin(user, fun) do
    Repo.put_org_id(user.organization_id)

    if Repo.exists?(from(u in User, where: u.id == ^user.id and u.role == "admin"),
         skip_org_id: true
       ),
       do: fun.(),
       else: {:error, :not_admin}
  end
end
