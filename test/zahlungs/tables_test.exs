defmodule Zahlungs.TablesTest do
  # Not async: writing tables takes gap locks on dining_tables that the
  # sandbox holds until the test ends, which stalls a parallel table test.
  use Zahlungs.DataCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.Tables

  defp admin do
    {:ok, admin} = Zahlungs.Accounts.set_user_role(user_fixture(), "admin")
    admin
  end

  test "set_count creates 1..n with distinct 22-char tokens" do
    store = coffee_store_fixture()
    assert {:ok, %{table_count: 3}} = Tables.set_count(admin(), store, 3)

    tables = Tables.list(store)
    assert Enum.map(tables, & &1.number) == [1, 2, 3]
    assert Enum.all?(tables, &(&1.token =~ ~r/^[A-Za-z0-9_-]{22}$/))
    assert tables |> Enum.map(& &1.token) |> Enum.uniq() |> length() == 3
  end

  test "lowering hides the higher numbers, raising brings back the same tokens" do
    store = coffee_store_fixture()
    admin = admin()
    {:ok, _} = Tables.set_count(admin, store, 3)
    before = Map.new(Tables.list(store), &{&1.number, &1.token})

    {:ok, _} = Tables.set_count(admin, store, 1)
    assert Enum.map(Tables.list(store), & &1.number) == [1]

    {:ok, _} = Tables.set_count(admin, store, 3)
    assert Map.new(Tables.list(store), &{&1.number, &1.token}) == before
  end

  test "only coffee stores and only admins" do
    assert Tables.set_count(admin(), store_fixture(%{business_type: "retail"}), 2) ==
             {:error, :not_coffee}

    assert Tables.set_count(user_fixture(), coffee_store_fixture(), 2) == {:error, :not_admin}
  end

  test "the count must be 0..200" do
    store = coffee_store_fixture()
    admin = admin()

    for n <- [201, -1, "abc"] do
      assert Tables.set_count(admin, store, n) == {:error, :invalid_count}
    end

    assert {:ok, %{table_count: 0}} = Tables.set_count(admin, store, "0")
  end

  test "get_by_token finds an active table of an active coffee store, from any organization" do
    store = coffee_store_fixture()
    admin = admin()
    {:ok, _} = Tables.set_count(admin, store, 2)
    [one, two] = Tables.list(store)

    Zahlungs.Repo.put_org_id(nil)
    assert {:ok, %{table: %{id: id}, store: %{id: store_id}}} = Tables.get_by_token(one.token)
    assert id == one.id and store_id == store.id

    Zahlungs.Repo.put_org_id(store.organization_id)
    {:ok, _} = Tables.set_count(admin, store, 1)
    assert Tables.get_by_token(two.token) == {:error, :invalid}
    assert Tables.get_by_token("nope") == {:error, :invalid}
    assert Tables.get_by_token(nil) == {:error, :invalid}

    {:ok, _} = Zahlungs.Stores.set_store_active(store, false)
    assert Tables.get_by_token(one.token) == {:error, :invalid}
  end

  test "a table of a store that became retail is not valid" do
    store = coffee_store_fixture()
    {:ok, _} = Tables.set_count(admin(), store, 1)
    [one] = Tables.list(store)
    {:ok, _} = Zahlungs.Stores.update_store(store, %{business_type: "retail"})
    assert Tables.get_by_token(one.token) == {:error, :invalid}
  end

  test "regenerate gives a new token and the old one stops working" do
    store = coffee_store_fixture()
    admin = admin()
    {:ok, _} = Tables.set_count(admin, store, 1)
    [table] = Tables.list(store)

    assert Tables.regenerate(user_fixture(), table) == {:error, :not_admin}
    assert {:ok, renewed} = Tables.regenerate(admin, table)
    assert renewed.token != table.token
    assert Tables.get_by_token(table.token) == {:error, :invalid}
    assert {:ok, _} = Tables.get_by_token(renewed.token)
  end

  test "the QR code is an inline svg" do
    assert ZahlungsWeb.TableQr.svg("abc") =~ ~r/^<svg/
    assert ZahlungsWeb.TableQr.url("abc") =~ ~r{/m/abc$}
  end

  describe "setup reminder" do
    alias Zahlungs.Scope
    alias Zahlungs.Stores.Store

    defp ids(stores), do: Enum.map(stores, & &1.id)

    test "a coffee store with no tables needs setup, until it has tables" do
      admin = admin()
      store = coffee_store_fixture(%{name: "Kedai Contoh"})
      assert store.id in ids(Tables.needing_setup(Scope.for_user(admin, "all")))

      {:ok, _} = Tables.set_count(admin, store, 2)
      refute store.id in ids(Tables.needing_setup(Scope.for_user(admin, "all")))
    end

    test "a skipped store doesn't" do
      admin = admin()
      store = coffee_store_fixture()

      assert {:ok, %{table_setup_skipped: true}} = Tables.skip_setup(admin, store.id)
      refute store.id in ids(Tables.needing_setup(Scope.for_user(admin, "all")))
      assert {:ok, _} = Tables.skip_setup(admin, "#{store.id}")
    end

    test "retail, inactive and one store chosen" do
      admin = admin()
      store = coffee_store_fixture()
      retail = store_fixture(%{business_type: "retail"})
      inactive = coffee_store_fixture()
      {:ok, _} = Zahlungs.Stores.set_store_active(inactive, false)
      other = coffee_store_fixture()

      all = ids(Tables.needing_setup(Scope.for_user(admin, "all")))
      assert store.id in all
      refute retail.id in all
      refute inactive.id in all

      assert ids(Tables.needing_setup(Scope.for_user(admin, other.id))) == [other.id]
    end

    test "a store following a coffee organization" do
      admin = admin()

      Repo.update_all(
        from(o in Zahlungs.Organizations.Organization, where: o.id == ^default_org().id),
        set: [business_type: "coffee"]
      )

      store = store_fixture()
      assert is_nil(store.business_type)
      assert store.id in ids(Tables.needing_setup(Scope.for_user(admin, "all")))
    end

    test "only an admin, only the organization's stores" do
      admin = admin()
      store = coffee_store_fixture()
      foreign = in_org(organization_fixture(), fn -> coffee_store_fixture() end)

      assert Tables.skip_setup(user_fixture(), store.id) == {:error, :not_admin}
      assert Tables.skip_setup(admin, foreign.id) == {:error, :not_found}
      assert Tables.skip_setup(admin, "nope") == {:error, :not_found}

      for id <- [store.id, foreign.id] do
        refute Repo.get!(Store, id, skip_org_id: true).table_setup_skipped
      end
    end
  end
end
