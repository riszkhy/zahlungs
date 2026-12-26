defmodule Zahlungs.Home do
  @moduledoc """
  What an admin's home (`/home`) is made of: today's sales (per store when
  looking at all stores), the things that need doing, and the open shifts.

  It only reads, from the other contexts, with a fixed number of queries
  whatever the number of stores. A cashier's home doesn't use it.
  """

  alias Zahlungs.{
    Catalog,
    Customers,
    LocalTime,
    Repo,
    Sales,
    Scope,
    Services,
    ServiceWallets,
    Shifts,
    Stores,
    TableOrders,
    Tables
  }

  # An open shift older than this needs closing.
  @long_shift_seconds 24 * 3600
  @low_stock_threshold 5

  @doc """
  The admin's overview for the scope:

    * `sales_today` — `%{total, count}` of the scope's store(s);
    * `sales_by_store` — `Sales.sales_today_by_store/1` for all stores, `nil`
      when the scope has one store;
    * `actions` — counts, in this order: `table_orders` (waiting, `new`),
      `long_shifts`, `refunds_due`,
      `in_review`, `overdue_receivables` (customers; the organization's, not
      a store's), `low_stock`. Zero counts are kept: the page hides them;
    * `table_orders_oldest` — seconds the oldest waiting table order has
      waited, `nil` when none;
    * `open_shifts` — `%{shift, seconds, long?}`, oldest first.
    * `coffee?` — whether the page speaks to a coffee shop: a coffee store, or
      on all stores a coffee organization;
    * `top_today` — `Sales.top_products/4` of today, at most 5, in a coffee
      store (on all stores: a coffee organization); `nil` elsewhere;
    * `table_setup` — `Tables.needing_setup/1`: the coffee stores with no
      tables that weren't skipped; Home suggests setting them up;
    * `wallet` — `ServiceWallets.warning/1` of the organization, whatever the
      store; its `level` is nil when there is nothing to warn of.

  `now` (UTC) is when the shifts' and table orders' age is measured.
  """
  def admin_overview(%Scope{} = scope, now \\ NaiveDateTime.utc_now()) do
    open_shifts =
      scope
      |> Shifts.list_open_shifts()
      |> Enum.map(fn shift ->
        seconds = NaiveDateTime.diff(now, shift.opened_at)
        %{shift: shift, seconds: seconds, long?: seconds > @long_shift_seconds}
      end)

    table_orders = TableOrders.waiting(scope, now)

    %{
      sales_today: Sales.sales_summary_today(scope),
      sales_by_store: if(scope.store, do: nil, else: Sales.sales_today_by_store(scope)),
      actions: [
        table_orders: table_orders.count,
        long_shifts: Enum.count(open_shifts, & &1.long?),
        refunds_due: length(Services.list_refunds_due(scope)),
        in_review: Services.count_in_review(scope),
        overdue_receivables: Customers.count_overdue(),
        low_stock: Catalog.count_low_stock_products(scope, @low_stock_threshold)
      ],
      table_orders_oldest: table_orders.oldest_seconds,
      open_shifts: open_shifts,
      coffee?: coffee?(scope),
      top_today: top_today(scope),
      table_setup: Tables.needing_setup(scope),
      wallet: ServiceWallets.warning(Repo.get_org_id())
    }
  end

  # Best sellers matter to a coffee shop preparing its ingredients.
  @top_today 5

  defp top_today(scope) do
    if coffee?(scope) do
      today = LocalTime.today(scope.store)
      Sales.top_products(scope, today, today, @top_today)
    end
  end

  defp coffee?(%Scope{store: nil, organization: %{business_type: type}}), do: type == "coffee"
  defp coffee?(%Scope{store: nil}), do: false
  defp coffee?(%Scope{store: store}), do: Stores.business_type(store) == "coffee"
end
