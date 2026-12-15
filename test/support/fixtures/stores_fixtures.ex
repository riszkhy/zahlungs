defmodule Zahlungs.StoresFixtures do
  @moduledoc """
  Test helpers for stores and scopes.

  Per-store data needs a store, so each test gets a **default store** of its own
  (created on first use). `user_fixture/1`, `product_fixture/1` and the helpers
  below all use it unless told otherwise, which keeps a test's data apart from
  the rows already in the database.
  """

  alias Zahlungs.{Scope, Stores}

  @doc """
  An organization (active unless told otherwise). Does not make it the current
  one — use `in_org/2` or build a scope for one of its users.
  """
  def organization_fixture(attrs \\ %{}) do
    n = System.unique_integer([:positive])

    Zahlungs.Repo.insert!(
      struct(
        %Zahlungs.Organizations.Organization{
          name: "Org #{n}",
          status: "active",
          # Every payment method, as organizations from before the setting have.
          accepts_qris: true,
          accepts_card: true,
          accepts_transfer: true,
          accepts_credit: true
        },
        Map.new(attrs)
      )
    )
  end

  @doc """
  The calling test's own organization, created (and made current) the first
  time it is asked for. Fixtures use it unless told otherwise.
  """
  def default_org do
    Process.get(:default_test_org) ||
      tap(organization_fixture(), fn org ->
        Process.put(:default_test_org, org)
        Zahlungs.Repo.put_org_id(org.id)
      end)
  end

  @doc "Leaves the test's own organization with cash and these payment methods only."
  def take_only(methods) do
    default_org()
    user = Zahlungs.AccountsFixtures.user_fixture()
    {:ok, admin} = Zahlungs.Accounts.set_user_role(user, "admin")
    {:ok, org} = Zahlungs.Organizations.set_payment_methods(admin, methods)
    org
  end

  @doc """
  An active transfer account of the test's own organization (Bank Contoh, a
  made-up unique number, Toko Contoh), added by an admin of it.
  """
  def transfer_account_fixture(attrs \\ %{}) do
    default_org()

    {:ok, admin} =
      Zahlungs.Accounts.set_user_role(Zahlungs.AccountsFixtures.user_fixture(), "admin")

    n = System.unique_integer([:positive]) |> rem(10_000_000_000) |> Integer.to_string()

    {:ok, account} =
      Zahlungs.TransferAccounts.create(
        admin,
        Map.merge(
          %{
            bank_name: "Bank Contoh",
            account_number: String.pad_leading(n, 10, "1"),
            account_holder: "Toko Contoh"
          },
          Map.new(attrs)
        )
      )

    account
  end

  @doc "An active transfer account of another, new organization (Bank Lain)."
  def other_org_transfer_account_fixture do
    default_org()

    in_org(organization_fixture(), fn ->
      user = Zahlungs.AccountsFixtures.user_fixture(store_id: store_fixture().id)
      {:ok, admin} = Zahlungs.Accounts.set_user_role(user, "admin")

      {:ok, account} =
        Zahlungs.TransferAccounts.create(admin, %{
          bank_name: "Bank Lain",
          account_number: "9876543210",
          account_holder: "Toko Contoh"
        })

      account
    end)
  end

  @doc "Runs `fun` with `org` as the current organization, then restores the previous one."
  def in_org(org, fun) do
    previous = Zahlungs.Repo.get_org_id()
    Zahlungs.Repo.put_org_id(org.id)

    try do
      fun.()
    after
      Zahlungs.Repo.put_org_id(previous)
    end
  end

  @doc "A store in the current organization (the test's default one unless inside `in_org/2`)."
  def store_fixture(attrs \\ %{}) do
    default_org()
    n = System.unique_integer([:positive])

    {:ok, store} =
      attrs
      |> Enum.into(%{name: "Store #{n}", code: "T" <> Integer.to_string(n, 36)})
      |> Stores.create_store()

    store
  end

  @doc "A coffee-shop store in the current organization."
  def coffee_store_fixture(attrs \\ %{}),
    do: store_fixture(Map.merge(%{business_type: "coffee"}, Map.new(attrs)))

  @doc "The calling test's own store, created the first time it is asked for."
  def default_store do
    Process.get(:default_test_store) ||
      in_org(default_org(), fn ->
        tap(store_fixture(), &Process.put(:default_test_store, &1))
      end)
  end

  @doc "The scope a user acts with (their store, or the default for an admin)."
  def scope(user), do: Scope.for_user(user)

  @doc "A scope for a store with no acting user — the default store unless given."
  def store_scope(store \\ nil), do: Scope.for_store(store || default_store())

  @doc "An admin's scope over all stores."
  def all_stores_scope(admin), do: Scope.for_user(admin, "all")
end
