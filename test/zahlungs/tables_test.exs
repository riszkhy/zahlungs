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
end
