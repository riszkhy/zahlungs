defmodule Zahlungs.CatalogFixtures do
  @moduledoc """
  Test helpers for creating entities via the `Zahlungs.Catalog` context.
  """

  alias Zahlungs.Catalog

  def unique_sku, do: "SKU-#{System.unique_integer([:positive])}"

  def category_fixture(attrs \\ %{}) do
    Zahlungs.StoresFixtures.default_org()
    attrs = Enum.into(attrs, %{name: "Category #{System.unique_integer([:positive])}"})
    {:ok, category} = Catalog.create_category(attrs)
    category
  end

  def supplier_fixture(attrs \\ %{}) do
    Zahlungs.StoresFixtures.default_org()
    attrs = Enum.into(attrs, %{name: "Supplier #{System.unique_integer([:positive])}"})
    {:ok, supplier} = Catalog.create_supplier(attrs)
    supplier
  end

  def product_fixture(attrs \\ %{}) do
    attrs =
      Enum.into(attrs, %{
        sku: unique_sku(),
        name: "Product #{System.unique_integer([:positive])}",
        price: Decimal.new("1000"),
        stock: 10
      })

    {:ok, product} = Catalog.create_product(Zahlungs.StoresFixtures.store_scope(), attrs)
    product
  end

  @doc "A menu item (no stock) at a price and a cost."
  def menu_fixture(attrs \\ %{}) do
    product_fixture(Enum.into(attrs, %{kind: "menu", stock: 0}))
  end

  @doc """
  An option group of the current organization, saved by an admin of it.
  `options` are `{name, price, cost}` or maps; `products` the menu items it is
  attached to.
  """
  def option_group_fixture(attrs \\ %{}) do
    Zahlungs.StoresFixtures.default_org()
    attrs = Map.new(attrs)
    {products, attrs} = Map.pop(attrs, :products, [])

    options =
      attrs
      |> Map.get(:options, [{"Reguler", 0, 0}, {"Besar", 5000, 2000}])
      |> Enum.map(fn
        {name, price, cost} -> %{name: name, price: price, cost: cost}
        option -> option
      end)

    {:ok, group} =
      Zahlungs.MenuOptions.save_group(
        group_admin(),
        %Zahlungs.MenuOptions.Group{},
        %{name: "Grup #{System.unique_integer([:positive])}", kind: "one"}
        |> Map.merge(attrs)
        |> Map.merge(%{options: options, product_ids: Enum.map(products, & &1.id)})
      )

    group
  end

  # One admin per test is enough to save its groups.
  defp group_admin do
    Process.get(:option_group_admin) ||
      Zahlungs.AccountsFixtures.user_fixture()
      |> Zahlungs.Accounts.set_user_role("admin")
      |> elem(1)
      |> tap(&Process.put(:option_group_admin, &1))
  end

  @doc "The id of a group's option by its name."
  def option_id(group, name), do: Enum.find(group.options, &(&1.name == name)).id

  @doc "Units of the product on hand in a store (the test's default store unless given)."
  def stock_of(product, store \\ nil) do
    Catalog.get_product!(Zahlungs.StoresFixtures.store_scope(store), product.id).stock
  end
end
