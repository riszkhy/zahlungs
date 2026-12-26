defmodule Zahlungs.ServicesFixtures do
  @moduledoc """
  Test helpers for PPOB services: deposit accounts, service products and
  service transactions.
  """

  alias Zahlungs.Deposits.Account
  alias Zahlungs.Repo
  alias Zahlungs.Services.Product
  alias Zahlungs.Stores.Store

  @doc "A deposit account in the current organization (active unless told otherwise)."
  def deposit_account_fixture(attrs \\ %{}) do
    Zahlungs.StoresFixtures.default_org()

    {:ok, account} =
      attrs
      |> Enum.into(%{name: "Deposit #{System.unique_integer([:positive])}"})
      |> then(&Account.changeset(%Account{}, &1))
      |> Repo.insert()

    account
  end

  @doc "Changes a deposit account, as the platform operator would."
  def change_deposit_account(account, attrs) do
    {:ok, account} = account |> Account.changeset(attrs) |> Repo.update()
    account
  end

  @typed ~w(name category operator provider_code provider_check_code owner_check ask_months cost
            margin_type margin_value api_extra_fee price_rounding active)a

  @doc """
  A service product the organization typed itself, as before products came from
  the platform operator's list: pulsa, cost 10.150, margin Rp 1.850 (price
  12.000) unless told otherwise.
  """
  def service_product_fixture(attrs \\ %{}) do
    Zahlungs.StoresFixtures.default_org()

    attrs =
      Enum.into(attrs, %{
        name: "Pulsa #{System.unique_integer([:positive])}",
        category: "pulsa",
        cost: "10150",
        margin_type: "amount",
        margin_value: "1850"
      })

    %Product{}
    |> Ecto.Changeset.cast(attrs, @typed)
    |> Zahlungs.Organizations.put_organization()
    |> Repo.insert!()
  end

  def change_service_product(product, attrs),
    do: product |> Ecto.Changeset.cast(attrs, @typed) |> Repo.update!()

  def delete_service_product(product) do
    now = NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)
    product |> Ecto.Changeset.change(deleted_at: now) |> Repo.update!()
  end

  @doc """
  A service recorded by `user` (who must be on a shift, in a store with a
  deposit account): to 081234567890, paid in exact cash, unless `attrs` (string
  keys, as `Services.record/3` takes them) say otherwise.
  """
  def service_fixture(user, product, attrs \\ %{}) do
    attrs = Map.new(attrs, fn {key, value} -> {to_string(key), value} end)
    {:ok, %{price: price}} = Zahlungs.Services.price_for(product, attrs["bill_amount"])

    {:ok, transaction} =
      Zahlungs.Services.record(
        user,
        product.id,
        Map.merge(
          %{
            "customer_ref" => "081234567890",
            "payment_method" => "cash",
            "amount_paid" => Decimal.to_string(price)
          },
          attrs
        )
      )

    transaction
  end

  @doc "A deposit account in api mode, on the fake provider, with secret \"rahasia-uji\"."
  def api_account_fixture(attrs \\ %{}) do
    attrs
    |> Enum.into(%{mode: "api", provider: "fake", credentials: %{"secret" => "rahasia-uji"}})
    |> deposit_account_fixture()
  end

  @doc "The test's default store, selling from a new api account on the fake provider."
  def api_store_fixture do
    assign_account(Zahlungs.StoresFixtures.default_store(), api_account_fixture())
  end

  @doc "A tagihan PLN product for api accounts: vendor code PLNPASCA, 3.000 added per sheet on api (manual: provider fee 1.500, admin 3.000)."
  def api_product_fixture(attrs \\ %{}) do
    attrs
    |> Enum.into(%{
      name: "Tagihan PLN #{System.unique_integer([:positive])}",
      category: "tagihan",
      provider_code: "PLNPASCA",
      cost: "1500",
      margin_value: "3000",
      api_extra_fee: "3000"
    })
    |> service_product_fixture()
  end

  @doc "Makes `account` the one `store` sells services from."
  def assign_account(store, account) do
    store |> Store.deposit_account_changeset(account.id) |> Repo.update!()
  end
end
