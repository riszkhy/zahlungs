defmodule ZahlungsWeb.CashierLive.Cart do
  @moduledoc """
  The cashier screen's cart lines, as plain data. A line is a product with, for
  a menu item, the options chosen and a note: equal ones are one line, known by
  its `id` (the product's id when it has neither).

  Prices here are only what the screen shows; `Zahlungs.Sales.create_sale/3`
  reads them again.
  """

  alias Zahlungs.MenuOptions

  @doc """
  A line of `product`. `fit` is what its options come to
  (`Zahlungs.MenuOptions.fit/2`); `missing` names the groups still to answer.
  """
  def line(product, quantity, fit \\ nil, note \\ nil) do
    options = if fit, do: fit.options, else: []

    %{
      id: id(product.id, Enum.map(options, & &1.id), note),
      product_id: product.id,
      name: product.name,
      sku: product.sku,
      kind: product.kind,
      unit_price: Decimal.add(product.price, MenuOptions.extra(options, :price)),
      quantity: quantity,
      stock: product.stock,
      category_id: product.category_id,
      consignment: product.consignment,
      options: options,
      missing: if(fit, do: fit.missing, else: []),
      note: note
    }
  end

  defp id(product_id, [], nil), do: to_string(product_id)

  defp id(product_id, option_ids, note),
    do: "#{product_id}:#{option_ids |> Enum.sort() |> Enum.join(",")}:#{note}"

  @doc "The line with this id (an event's, a number or text), or nil."
  def find(cart, id), do: Enum.find(cart, &(&1.id == to_string(id)))

  @doc "Adds a line; one that is there already gets its units, up to the stock."
  def add(cart, line) do
    case find(cart, line.id) do
      nil -> cart ++ [line]
      there -> set_quantity(cart, line.id, there.quantity + line.quantity)
    end
  end

  @doc "Adds up equal lines."
  def merge(lines), do: Enum.reduce(lines, [], &add(&2, &1))

  @doc "Sets a line's quantity, at least 1 and at most its stock."
  def set_quantity(cart, id, quantity) do
    Enum.map(cart, fn line ->
      if line.id == to_string(id),
        do: %{line | quantity: quantity |> min(line.stock) |> max(1)},
        else: line
    end)
  end

  def remove(cart, id), do: Enum.reject(cart, &(&1.id == to_string(id)))

  @doc """
  Makes the line `id` into `line` in its place: `:all` its units, or `:one` of
  them, the rest staying as they were.
  """
  def replace(cart, id, line, which) do
    cart
    |> Enum.flat_map(fn old ->
      cond do
        old.id != to_string(id) -> [old]
        which == :one and old.quantity > 1 -> [less_one(old), %{line | quantity: 1}]
        true -> [%{line | quantity: old.quantity}]
      end
    end)
    |> merge()
  end

  defp less_one(line), do: %{line | quantity: line.quantity - 1}

  @doc """
  The cart at today's prices and options, and what was dropped from it as
  `[{name, [option_name]}]`. `products` and `groups` are by product id; a
  product that isn't there keeps its line, for the sale to answer.
  """
  def refresh(cart, products, groups) do
    fresh = Enum.map(cart, &refresh_line(&1, products[&1.product_id], groups))

    dropped =
      for {old, new} <- Enum.zip(cart, fresh),
          names = lost(old, new.options),
          names != [],
          do: {old.name, names}

    {merge(fresh), dropped}
  end

  defp refresh_line(line, nil, _groups), do: line

  defp refresh_line(line, product, groups) do
    fit = MenuOptions.fit(groups[product.id] || [], Enum.map(line.options, & &1.id))
    note = if product.kind == "menu", do: line.note
    line(%{product | stock: line.stock}, line.quantity, fit, note)
  end

  @doc "The names, as the line has them, of its options that aren't in `options`."
  def lost(line, options) do
    ids = Enum.map(options, & &1.id)
    for option <- line.options, option.id not in ids, do: option.name
  end

  @doc "The first line with a question still open, or nil."
  def incomplete(cart), do: Enum.find(cart, &(&1.missing != []))

  @doc "Is there something in the cart, with every question answered?"
  def complete?(cart), do: cart != [] and is_nil(incomplete(cart))

  @doc "The cart as `Zahlungs.Sales.create_sale/3` takes it."
  def for_sale(cart) do
    Enum.map(
      cart,
      &%{
        product_id: &1.product_id,
        quantity: &1.quantity,
        option_ids: Enum.map(&1.options, fn option -> option.id end),
        note: &1.note
      }
    )
  end

  @doc """
  Is `sale` of these very lines (as `for_sale/1` gives them): the same products,
  quantities, options and notes?
  """
  def sold_as?(lines, sale) do
    sold =
      for item <- sale.items,
          do: contents(item, Enum.map(item.options, & &1.option_id))

    Enum.sort(sold) == lines |> Enum.map(&contents(&1, &1.option_ids)) |> Enum.sort()
  end

  defp contents(line, option_ids),
    do: {line.product_id, line.quantity, Enum.sort(option_ids), line.note}
end
