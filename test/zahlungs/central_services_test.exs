defmodule Zahlungs.CentralServicesTest do
  # Not async: the account and the products are the whole platform's.
  use Zahlungs.DataCase, async: false

  import Ecto.Query
  import Zahlungs.AccountsFixtures
  import Zahlungs.CentralServicesFixtures

  alias Zahlungs.{Accounts, CentralServices}
  alias Zahlungs.Services.Provider.Sbi.StubClient

  setup do
    clear_central_services()
    %{operator: superadmin_fixture()}
  end

  defp not_operators do
    cashier = user_fixture()
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    [cashier, admin, %{admin | role: "superadmin"}]
  end

  defp save(operator, credentials, provider \\ "sbi") do
    CentralServices.save_account(operator, %{
      "provider" => provider,
      "credentials" => credentials
    })
  end

  defp ok(data), do: {:ok, 200, %{"status" => "success", "code" => 200, "data" => data}}

  describe "the account" do
    test "is one, saved again in place, its secrets encrypted", %{operator: operator} do
      assert CentralServices.get_account(operator) == {:ok, nil}
      {:ok, _} = save(operator, credentials())
      {:ok, account} = save(operator, %{"member_id" => "M2"})

      assert [{1, stored}] =
               Repo.all(from a in "central_service_accounts", select: {a.id, a.credentials})

      for secret <- ["4711", "rahasia-uji"] do
        refute stored =~ secret
        refute inspect(account) =~ secret
      end

      assert CentralServices.public_values(account) == %{"member_id" => "M2"}
    end

    test "keeps what is stored for a blank field", %{operator: operator} do
      {:ok, _} = save(operator, credentials())

      {:ok, account} =
        save(operator, %{"member_id" => "M2", "pin" => "", "password" => " "})

      assert {:ok, _adapter, %{"member_id" => "M2", "pin" => "4711", "password" => "rahasia-uji"}} =
               CentralServices.connection(account)
    end

    test "starts empty with another provider", %{operator: operator} do
      {:ok, _} = save(operator, credentials())
      assert {:error, changeset} = save(operator, %{}, "fake")
      assert errors_on(changeset).credentials == ["lengkapi kredensial penyedia"]

      {:ok, fake} = save(operator, %{"secret" => "x1"}, "fake")
      assert {:ok, _, %{"secret" => "x1"} = kept} = CentralServices.connection(fake)
      assert map_size(kept) == 1
      assert {:error, _} = save(operator, %{"member_id" => "M1"})
    end

    test "needs a known provider and its credentials", %{operator: operator} do
      assert {:error, changeset} = save(operator, credentials(), "entah")
      assert errors_on(changeset).provider == ["pilih penyedia"]
      assert {:error, changeset} = save(operator, %{"member_id" => "M1"})
      assert errors_on(changeset).credentials == ["lengkapi kredensial penyedia"]
      assert CentralServices.get_account(operator) == {:ok, nil}
    end

    test "is the platform operator's only", %{operator: operator} do
      central_account_fixture(operator)

      for user <- not_operators() do
        assert CentralServices.get_account(user) == {:error, :not_platform_admin}
        assert save(user, credentials()) == {:error, :not_platform_admin}
        assert CentralServices.check(user) == {:error, :not_platform_admin}
      end
    end

    test "is checked by asking the provider for the balance", %{operator: operator} do
      assert CentralServices.check(operator) == {:error, :no_account}
      central_account_fixture(operator)

      StubClient.expect("balance", ok(%{"saldo" => 2_450_000}))
      assert {:ok, balance} = CentralServices.check(operator)
      assert Decimal.equal?(balance, 2_450_000)

      StubClient.expect("balance", {:error, :timeout})
      assert CentralServices.check(operator) == {:error, "SBI tidak menjawab."}

      Repo.update_all("central_service_accounts", set: [credentials: "rusak"])

      assert CentralServices.check(operator) ==
               {:error, "Kredensial tidak bisa dibaca. Isi ulang kredensialnya."}

      # And it can be filled in again.
      assert {:ok, _} = save(operator, credentials())
    end
  end
end
