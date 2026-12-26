defmodule ZahlungsWeb.CashierLive.CartBackup do
  @moduledoc """
  The copy of the cart a cashier's tablet keeps, so that a lost connection, a
  reload or a restart doesn't lose the cart (spec
  `docs/superpowers/specs/2026-10-15-kasir-tahan-putus-design.md`). The
  `CartKeeper` hook stores it and sends it back to a new screen.

  It holds ids, quantities and the amounts typed, no names or costs. The prices
  in it only tell whether one changed; they are never charged.
  """

  alias Zahlungs.MenuOptions
  alias Zahlungs.Sales.Sale
  alias ZahlungsWeb.CashierLive.Cart

  @version 1

  # A copy past these isn't one of ours. It must never crash the screen: the
  # tablet would send it again to the next one.
  @max_id 9_223_372_036_854_775_807
  @max_quantity 1_000_000
  @max_lines 500
  @max_options 100

  @doc "The copy of the cart on the screen with these assigns."
  def snapshot(assigns) do
    %{
      v: @version,
      user_id: assigns.current_user.id,
      shift_id: assigns.shift && assigns.shift.id,
      key: assigns.cart_key,
      items: Enum.map(assigns.cart, &item/1),
      discount: assigns.discount,
      tax: assigns.tax,
      amount_paid: assigns.amount_paid,
      payment_method: assigns.payment_method,
      transfer_account_id: assigns.transfer_account_id,
      customer_id: assigns.credit_customer && assigns.credit_customer.id,
      down_payment: assigns.down_payment,
      due_date: assigns.due_date,
      table_order_id: assigns.table_order && assigns.table_order.id
    }
  end

  defp item(line) do
    price = line.unit_price |> Decimal.normalize() |> Decimal.to_string(:normal)
    [line.product_id, line.quantity, price, Enum.map(line.options, & &1.id), line.note]
  end

  @doc """
  Reads a copy a tablet sent, trusting nothing in it: `{:ok, copy}` with its
  items as `%{product_id, quantity, price, option_ids, note}`, or `:error` when
  it isn't one. Amounts, ids and a method that make no sense are left out. The
  key is not checked here.
  """
  def parse(
        %{"v" => @version, "user_id" => user, "shift_id" => shift, "key" => key, "items" => items} =
          copy
      )
      when is_integer(user) and is_integer(shift) and is_binary(key) and is_list(items) and
             length(items) <= @max_lines do
    items = Enum.map(items, &parse_item/1)

    if :error in items,
      do: :error,
      else:
        {:ok,
         %{
           user_id: user,
           shift_id: shift,
           key: key,
           items: items,
           discount: amount(copy["discount"]),
           tax: amount(copy["tax"]),
           amount_paid: amount(copy["amount_paid"]),
           payment_method: method(copy["payment_method"]),
           transfer_account_id: id(copy["transfer_account_id"]),
           customer_id: id(copy["customer_id"]),
           down_payment: amount(copy["down_payment"]),
           due_date: date(copy["due_date"]),
           table_order_id: id(copy["table_order_id"])
         }}
  end

  def parse(_copy), do: :error

  defguardp is_id(id) when is_integer(id) and id > 0 and id <= @max_id

  defp parse_item([product_id, quantity, price, option_ids, note])
       when is_id(product_id) and is_integer(quantity) and quantity > 0 and
              quantity <= @max_quantity and is_list(option_ids) and
              length(option_ids) <= @max_options do
    price = amount(price)

    if price == "" or not Enum.all?(option_ids, &is_id/1),
      do: :error,
      else: %{
        product_id: product_id,
        quantity: quantity,
        price: Decimal.new(price),
        option_ids: option_ids,
        note: note(note)
      }
  end

  defp parse_item(_item), do: :error

  # Plain digits as the screen keeps them ("1500.50", "-5"), never "1e999999".
  defp amount(text) when is_binary(text) and byte_size(text) <= 20,
    do: if(text =~ ~r/\A-?\d+(\.\d+)?\z/, do: text, else: "")

  defp amount(_other), do: ""

  defp id(id) when is_id(id), do: id
  defp id(_other), do: nil

  defp method(method), do: if(method in Sale.payment_methods(), do: method, else: "cash")

  defp date(text) when is_binary(text) do
    case Date.from_iso8601(text) do
      {:ok, _date} -> text
      _ -> nil
    end
  end

  defp date(_other), do: nil

  defp note(text) do
    case MenuOptions.clean_note(text) do
      {:ok, note} -> note
      {:error, _} -> nil
    end
  end

  @doc """
  The cart lines of a copy's items as they can be sold now, and what the cashier
  should know about the difference. `products` and `groups` (option groups) are
  by product id; `business_type` is the store's.
  """
  def rebuild(items, products, groups, business_type) do
    rebuilt = Enum.map(items, &rebuild_item(&1, products[&1.product_id], groups, business_type))
    lines = for {%{} = line, _note} <- rebuilt, do: line
    notes = for {_line, note} when is_binary(note) <- rebuilt, do: note

    gone =
      if Enum.any?(rebuilt, &(&1 == :gone)),
        do: ["Barang yang sudah dihapus dari katalog dikeluarkan."],
        else: []

    {Cart.merge(lines), notes ++ gone}
  end

  defp rebuild_item(_item, nil, _groups, _type), do: :gone

  defp rebuild_item(_item, %{kind: "menu", name: name}, _groups, "retail"),
    do: {nil, "#{name} dihapus: tidak dijual lagi."}

  defp rebuild_item(_item, %{active: false, name: name}, _groups, _type),
    do: {nil, "#{name} dihapus: tidak dijual lagi."}

  defp rebuild_item(_item, %{stock: stock, name: name}, _groups, _type) when stock <= 0,
    do: {nil, "#{name} dihapus: stok habis."}

  defp rebuild_item(item, product, groups, _type) do
    fit = MenuOptions.fit(groups[product.id] || [], item.option_ids)
    note = if product.kind == "menu", do: item.note
    line = Cart.line(product, min(item.quantity, product.stock), fit, note)
    {line, note_on(line, item, fit)}
  end

  defp note_on(line, item, fit) do
    [
      fit.dropped? && "Pilihan #{line.name} berubah. Periksa lagi.",
      (not fit.dropped? and not Decimal.equal?(line.unit_price, item.price)) &&
        "Harga #{line.name} berubah.",
      line.quantity < item.quantity &&
        "Jumlah #{line.name} dikurangi ke #{line.quantity} (sisa stok)."
    ]
    |> Enum.filter(& &1)
    |> case do
      [] -> nil
      notes -> Enum.join(notes, " ")
    end
  end
end
