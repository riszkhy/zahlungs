defmodule Zahlungs.Services.CentralProfit do
  @moduledoc """
  What central services earned the platform operator (spec
  `docs/superpowers/specs/2026-12-23-saldo-menipis-laporan-untung-design.md`):
  harga usaha (`cost`, what the organization paid) less what the provider
  charged (`provider_cost`). For the operator only: an organization never sees
  either `provider_cost` or this.

  Read only and worked out when asked, so a correction shows at once, with a
  fixed number of queries whatever the number of organizations.
  """
  import Ecto.Query

  alias Zahlungs.Accounts
  alias Zahlungs.Accounts.User
  alias Zahlungs.{LocalTime, Repo}
  alias Zahlungs.Services.Transaction

  @doc """
  The central services made from `from` to `to` (days of the default zone,
  both included), of every organization, also one that has left since:

    * `count`, `price` (harga usaha), `cost` (the provider's) and `profit` of
      the successes, and the same per row of `by_organization` (`id`, `name`)
      and `by_category` (`category`), the largest profit first;
    * `unknown_cost` — successes without a recorded cost, in none of the sums;
    * `decided_failures` — `%{count, cost}` of failures a person decided
      (review, correction or mark). The organization got its balance back, but
      the provider may have kept the money: only its history knows, so it is
      named and not subtracted;
    * `in_review` — those contradicted by the provider, undecided yet.

  `{:ok, report}` or `{:error, :not_platform_admin | :invalid_range}`.
  """
  def report(%User{} = operator, %Date{} = from, %Date{} = to) do
    cond do
      not Accounts.platform_admin?(operator) -> {:error, :not_platform_admin}
      Date.compare(from, to) == :gt -> {:error, :invalid_range}
      true -> {:ok, build(from, to)}
    end
  end

  defp build(from, to) do
    {start, finish} = LocalTime.day_range(from, to)

    central =
      from t in Transaction,
        where: t.source == "central" and t.inserted_at >= ^start and t.inserted_at <= ^finish

    earned = where(central, [t], t.status == "success" and not is_nil(t.provider_cost))
    by_organization = by_organization(earned)

    by_organization
    |> total()
    |> Map.merge(%{
      by_organization: by_organization,
      by_category: by_category(earned),
      unknown_cost: count(where(central, [t], t.status == "success" and is_nil(t.provider_cost))),
      decided_failures: decided_failures(central),
      in_review: count(where(central, [t], not is_nil(t.review_reason)))
    })
  end

  defp by_organization(earned) do
    Repo.all(
      from t in earned,
        join: s in assoc(t, :store),
        join: o in assoc(s, :organization),
        group_by: [o.id, o.name],
        order_by: [o.name, o.id],
        select: %{
          id: o.id,
          name: o.name,
          count: count(t.id),
          price: sum(t.cost),
          cost: sum(t.provider_cost)
        }
    )
    |> with_profit()
  end

  defp by_category(earned) do
    Repo.all(
      from t in earned,
        group_by: t.category,
        order_by: t.category,
        select: %{
          category: t.category,
          count: count(t.id),
          price: sum(t.cost),
          cost: sum(t.provider_cost)
        }
    )
    |> with_profit()
  end

  # The sort is stable: equal profits stay in the query's order.
  defp with_profit(rows) do
    rows
    |> Enum.map(&Map.put(&1, :profit, Decimal.sub(&1.price, &1.cost)))
    |> Enum.sort_by(& &1.profit, {:desc, Decimal})
  end

  defp total(rows) do
    sum = fn key -> Enum.reduce(rows, Decimal.new(0), &Decimal.add(&1[key], &2)) end
    count = rows |> Enum.map(& &1.count) |> Enum.sum()
    %{count: count, price: sum.(:price), cost: sum.(:cost), profit: sum.(:profit)}
  end

  defp decided_failures(central) do
    Repo.one(
      from t in central,
        where: t.status == "failed" and is_nil(t.review_reason),
        where:
          not is_nil(t.reviewed_at) or not is_nil(t.corrected_at) or not is_nil(t.resolved_by_id),
        select: %{count: count(t.id), cost: coalesce(sum(t.provider_cost), 0)}
    )
    |> Map.update!(:cost, &Decimal.new/1)
  end

  defp count(query), do: Repo.aggregate(query, :count)
end
