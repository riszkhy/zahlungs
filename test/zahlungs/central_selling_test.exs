defmodule Zahlungs.CentralSellingTest do
  # Not async: the operator's account is one row for everybody.
  use Zahlungs.DataCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.CentralServicesFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{Accounts, CentralServices}
  alias Zahlungs.Organizations.Organization

  setup do
    default_org()
    clear_central_services()
    operator = superadmin_fixture()
    %{operator: operator, org: organization_fixture()}
  end

  test "an organization starts with its own accounts", %{org: org} do
    assert CentralServices.source(org.id) == "own"
  end

  test "central needs the operator's SBI account", %{operator: operator, org: org} do
    assert CentralServices.set_source(operator, org.id, "central") == {:error, :no_account}
    assert CentralServices.source(org.id) == "own"
  end

  test "it is switched there and back, with who and when", %{operator: operator, org: org} do
    central_account_fixture(operator)

    assert {:ok, %Organization{} = switched} =
             CentralServices.set_source(operator, org.id, "central")

    assert switched.service_source_by_id == operator.id
    assert %NaiveDateTime{} = switched.service_source_at
    assert CentralServices.source(org.id) == "central"
    assert CentralServices.source(default_org().id) == "own"

    other = superadmin_fixture()
    assert {:ok, same} = CentralServices.set_source(other, org.id, "central")
    assert same.service_source_by_id == operator.id

    assert {:ok, back} = CentralServices.set_source(other, org.id, "own")
    assert back.service_source_by_id == other.id
    assert CentralServices.source(org.id) == "own"
  end

  test "only the platform operator switches, by the role in the database", %{org: org} do
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")

    for user <- [user_fixture(), admin, %{admin | role: "superadmin"}] do
      assert CentralServices.set_source(user, org.id, "own") == {:error, :not_platform_admin}
    end
  end

  test "an unknown organization or source is refused", %{operator: operator, org: org} do
    assert CentralServices.set_source(operator, 0, "own") == {:error, :not_found}
    assert CentralServices.set_source(operator, org.id, "lain") == {:error, :invalid}
  end
end
