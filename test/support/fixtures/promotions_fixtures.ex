defmodule Zahlungs.PromotionsFixtures do
  @moduledoc """
  Test helpers for promotions. A promotion runs from yesterday to tomorrow in
  the default store's local date, on a fresh product, unless told otherwise.
  """

  alias Zahlungs.Accounts.User
  alias Zahlungs.{LocalTime, Promotions}
  alias Zahlungs.StoresFixtures

  @doc "An admin of the current organization, as a bare struct (no login needed)."
  def promo_admin do
    %User{role: "admin", organization_id: StoresFixtures.default_org().id}
  end

  def promotion_fixture(attrs \\ %{}) do
    today = LocalTime.today(StoresFixtures.default_store())

    attrs =
      Enum.into(attrs, %{
        name: "Promo #{System.unique_integer([:positive])}",
        kind: "percent",
        value: "10",
        starts_on: Date.add(today, -1),
        ends_on: Date.add(today, 1)
      })

    attrs =
      if Map.has_key?(attrs, :product_ids) or Map.has_key?(attrs, :category_ids),
        do: attrs,
        else: Map.put(attrs, :product_ids, [Zahlungs.CatalogFixtures.product_fixture().id])

    {:ok, promotion} = Promotions.create_promotion(promo_admin(), attrs)
    promotion
  end

  @doc "`promotion_fixture/1` as \"buy `buy`, get `free` free\"."
  def buy_get_fixture(buy, free, attrs \\ %{}) do
    attrs
    |> Enum.into(%{kind: "buy_get", buy_quantity: buy, free_quantity: free})
    |> promotion_fixture()
  end

  @doc "`promotion_fixture/1` taking `off` (\"10000\" or \"10%\") off a spend of `min_spend`."
  def spend_fixture(min_spend, off, attrs \\ %{}) do
    {kind, value} =
      case String.split(off, "%") do
        [percent, ""] -> {"spend_percent", percent}
        [amount] -> {"spend_amount", amount}
      end

    attrs
    |> Enum.into(%{kind: kind, value: value, min_spend: min_spend, product_ids: []})
    |> promotion_fixture()
  end
end
