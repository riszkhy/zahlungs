defmodule ZahlungsWeb.CashierLive.CartBackup do
  @moduledoc """
  The copy of the cart a cashier's tablet keeps, so that a lost connection, a
  reload or a restart doesn't lose the cart (spec
  `docs/superpowers/specs/2026-10-15-kasir-tahan-putus-design.md`). The
  `CartKeeper` hook stores it and sends it back to a new screen.

  It holds ids, quantities and the amounts typed, no names or costs. The prices
  in it only tell whether one changed; they are never charged.
  """

  @version 1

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
end
