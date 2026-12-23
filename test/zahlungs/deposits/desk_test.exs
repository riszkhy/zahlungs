defmodule Zahlungs.Deposits.DeskTest do
  @moduledoc """
  The platform operator's door to an organization's deposit accounts
  (`Zahlungs.Deposits.Desk`).
  """
  use Zahlungs.DataCase, async: true

  import Zahlungs.AccountsFixtures
  import Zahlungs.ServicesFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{Accounts, Deposits, Repo, Stores}
  alias Zahlungs.Deposits.{Account, Desk}

  setup do
    org = default_org()
    store = default_store()
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    %{org: org, store: store, admin: admin, operator: superadmin_fixture()}
  end

  # As the operator's process is: without an organization.
  defp desk(fun) do
    org_id = Repo.get_org_id()
    Repo.put_org_id(nil)

    try do
      fun.()
    after
      Repo.put_org_id(org_id)
    end
  end

  defp account_of(store), do: Stores.get_store!(store.id).deposit_account_id
  defp fresh(account), do: Repo.get!(Account, account.id)

  defp other_org do
    org = organization_fixture()
    in_org(org, fn -> {org, deposit_account_fixture(), store_fixture()} end)
  end

  test "is for the platform operator only", ctx do
    account = deposit_account_fixture()
    demoted = superadmin_fixture()
    {:ok, _} = Accounts.set_user_role(demoted, "admin")

    for user <- [ctx.admin, user_fixture(), demoted] do
      desk(fn ->
        assert {:error, :not_platform_admin} = Desk.overview(user, ctx.org.id)
        assert {:error, :not_platform_admin} = Desk.get_account(user, ctx.org.id, account.id)

        assert {:error, :not_platform_admin} =
                 Desk.update_account(user, ctx.org.id, account.id, %{"name" => "Diubah"})

        assert {:error, :not_platform_admin} =
                 Desk.assign_store(user, ctx.org.id, ctx.store.id, account.id)
      end)
    end

    assert fresh(account).name == account.name
    assert account_of(ctx.store) == nil
  end

  test "shows an organization's accounts and stores", ctx do
    first = deposit_account_fixture(%{name: "A Contoh"})
    second = deposit_account_fixture(%{name: "B Contoh", active: false})
    topup = %{"amount" => "500000", "source" => "outside"}
    {:ok, _} = Deposits.record_topup(ctx.admin, first, topup)
    assign_account(ctx.store, first)
    other_org()

    {:ok, overview} = desk(fn -> Desk.overview(ctx.operator, "#{ctx.org.id}") end)

    assert overview.organization.id == ctx.org.id

    assert [
             %{account: %{id: first_id}, balance: first_balance, stores: 1},
             %{account: %{id: second_id}, balance: second_balance, stores: 0}
           ] = overview.accounts

    assert {first_id, second_id} == {first.id, second.id}
    assert Decimal.equal?(first_balance, 500_000)
    assert Decimal.equal?(second_balance, 0)
    assert Enum.map(overview.stores, & &1.id) == [ctx.store.id]
  end

  test "changes an account and keeps secrets left blank", ctx do
    account = api_account_fixture()
    taken = deposit_account_fixture()
    {_org, elsewhere, _store} = other_org()

    save = fn attrs ->
      desk(fn -> Desk.update_account(ctx.operator, ctx.org.id, account.id, attrs) end)
    end

    assert {:ok, saved} =
             save.(%{"name" => "Konter Contoh", "credentials" => %{"secret" => ""}})

    assert saved.name == "Konter Contoh"
    assert {:ok, _adapter, %{"secret" => "rahasia-uji"}} = Deposits.provider(fresh(account))

    assert {:error, changeset} = save.(%{"name" => taken.name})
    assert errors_on(changeset)[:name]
    assert {:ok, _} = save.(%{"name" => elsewhere.name})
    assert fresh(account).organization_id == ctx.org.id
  end

  test "another tab's credentials survive", ctx do
    account = api_account_fixture()

    desk(fn ->
      {:ok, _} =
        Desk.update_account(ctx.operator, ctx.org.id, account.id, %{
          "credentials" => %{"secret" => "rahasia-baru"}
        })

      {:ok, _} =
        Desk.update_account(ctx.operator, ctx.org.id, account.id, %{"name" => "Nama Contoh"})
    end)

    assert {:ok, _adapter, %{"secret" => "rahasia-baru"}} = Deposits.provider(fresh(account))
  end

  test "assigns, changes and clears a store's account", ctx do
    [first, second] = [deposit_account_fixture(), deposit_account_fixture()]
    inactive = deposit_account_fixture(%{active: false})

    assign = fn account_id ->
      desk(fn -> Desk.assign_store(ctx.operator, ctx.org.id, "#{ctx.store.id}", account_id) end)
    end

    assert {:ok, %{deposit_account_id: id}} = assign.("#{first.id}")
    assert id == first.id
    assert {:ok, _} = assign.(second.id)
    assert account_of(ctx.store) == second.id

    assert {:error, :inactive_account} = assign.(inactive.id)
    assert account_of(ctx.store) == second.id

    # Turned off while the store uses it: saving the same choice changes nothing.
    desk(fn ->
      {:ok, _} =
        Desk.update_account(ctx.operator, ctx.org.id, second.id, %{"active" => "false"})
    end)

    assert {:ok, _} = assign.("#{second.id}")
    assert account_of(ctx.store) == second.id

    assert {:ok, _} = assign.("")
    assert account_of(ctx.store) == nil
  end

  test "ids of another organization, or no ids, aren't found", ctx do
    account = deposit_account_fixture()
    {_org, other_account, other_store} = other_org()
    odd = ["abc", "", "-1", "99999999999999999999", %{}, nil]

    desk(fn ->
      for id <- [other_account.id | odd] do
        assert {:error, :not_found} = Desk.get_account(ctx.operator, ctx.org.id, id)

        assert {:error, :not_found} =
                 Desk.update_account(ctx.operator, ctx.org.id, id, %{"name" => "Diubah"})
      end

      for id <- [other_store.id | odd] do
        assert {:error, :not_found} =
                 Desk.assign_store(ctx.operator, ctx.org.id, id, account.id)
      end

      for id <- [other_account.id, "abc", "-1", "99999999999999999999", %{}] do
        assert {:error, :not_found} =
                 Desk.assign_store(ctx.operator, ctx.org.id, ctx.store.id, id)
      end

      for id <- odd do
        assert {:error, :not_found} = Desk.overview(ctx.operator, id)
      end
    end)

    assert account_of(ctx.store) == nil
    refute Repo.get!(Account, other_account.id, skip_org_id: true).name == "Diubah"
  end
end
