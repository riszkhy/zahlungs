defmodule Zahlungs.Home do
  @moduledoc """
  What an admin's home (`/home`) is made of: today's sales (per store when
  looking at all stores), the things that need doing, and the open shifts.

  It only reads, from the other contexts, with a fixed number of queries
  whatever the number of stores. A cashier's home doesn't use it.
  """

  alias Zahlungs.{Catalog, Customers, Sales, Scope, Services, Shifts}

  # An open shift older than this needs closing.
  @long_shift_seconds 24 * 3600
  @low_stock_threshold 5

  @doc """
  The admin's overview for the scope:

    * `sales_today` — `%{total, count}` of the scope's store(s);
    * `sales_by_store` — `Sales.sales_today_by_store/1` for all stores, `nil`
      when the scope has one store;
    * `actions` — counts, in this order: `long_shifts`, `refunds_due`,
      `in_review`, `overdue_receivables` (customers; the organization's, not
      a store's), `low_stock`. Zero counts are kept: the page hides them;
    * `open_shifts` — `%{shift, seconds, long?}`, oldest first.

  `now` (UTC) is when the shifts' age is measured.
  """
  def admin_overview(%Scope{} = scope, now \\ NaiveDateTime.utc_now()) do
    open_shifts =
      scope
      |> Shifts.list_open_shifts()
      |> Enum.map(fn shift ->
        seconds = NaiveDateTime.diff(now, shift.opened_at)
        %{shift: shift, seconds: seconds, long?: seconds > @long_shift_seconds}
      end)

    %{
      sales_today: Sales.sales_summary_today(scope),
      sales_by_store: if(scope.store, do: nil, else: Sales.sales_today_by_store(scope)),
      actions: [
        long_shifts: Enum.count(open_shifts, & &1.long?),
        refunds_due: length(Services.list_refunds_due(scope)),
        in_review: Services.count_in_review(scope),
        overdue_receivables: length(Customers.receivables_report(overdue_only: true).rows),
        low_stock: Catalog.count_low_stock_products(scope, @low_stock_threshold)
      ],
      open_shifts: open_shifts
    }
  end
end
