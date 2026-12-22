defmodule Zahlungs.ServiceWalletsTest do
  # Not async: new wallets take gap locks the sandbox holds until the test ends.
  use Zahlungs.DataCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{Accounts, ServiceWallets}

  defp word, do: "Uji#{System.unique_integer([:positive])}x"

  defp top_up!(operator, org, amount, note \\ nil) do
    {:ok, entry} =
      ServiceWallets.top_up(operator, org.id, %{"amount" => amount, "note" => note})

    entry
  end

  defp equal?(decimal, number), do: Decimal.equal?(decimal, number)

  defp nothing_recorded?(org),
    do: ServiceWallets.count_entries(org.id) == 0 and equal?(ServiceWallets.balance(org.id), 0)

  defp listed(operator, search) do
    {:ok, rows} = ServiceWallets.list_wallets(operator, search: search)
    Enum.map(rows, &{&1.organization.id, Decimal.to_integer(Decimal.round(&1.balance))})
  end

  describe "the balance and its entries" do
    test "an organization without a wallet has 0" do
      assert equal?(ServiceWallets.balance(organization_fixture().id), 0)
    end

    test "a top-up and a correction move the balance, and the entries add up to it" do
      operator = superadmin_fixture()
      org = organization_fixture()

      topup = top_up!(operator, org, "1000000", "  transfer Bank Contoh ")

      assert {:ok, correction} =
               ServiceWallets.correct(operator, org.id, %{
                 "amount" => "-50000",
                 "note" => "salah ketik"
               })

      assert topup.kind == "topup"
      assert topup.note == "transfer Bank Contoh"
      assert topup.recorded_by_id == operator.id
      assert equal?(topup.balance_after, 1_000_000)
      assert correction.kind == "correction"
      assert equal?(correction.balance_after, 950_000)
      assert equal?(ServiceWallets.balance(org.id), 950_000)

      sum =
        org.id
        |> ServiceWallets.list_entries()
        |> Enum.reduce(Decimal.new(0), &Decimal.add(&1.amount, &2))

      assert equal?(sum, 950_000)
    end

    test "a correction may take the balance below zero" do
      org = organization_fixture()

      assert {:ok, entry} =
               ServiceWallets.correct(superadmin_fixture(), org.id, %{
                 "amount" => "-50000",
                 "note" => "salah ketik"
               })

      assert equal?(entry.balance_after, -50_000)
      assert equal?(ServiceWallets.balance(org.id), -50_000)
    end

    test "entries are newest first, paged, with who recorded them" do
      operator = superadmin_fixture()
      org = organization_fixture()
      [a, b, c] = for amount <- ~w(1000 2000 3000), do: top_up!(operator, org, amount).id

      assert org.id |> ServiceWallets.list_entries() |> Enum.map(& &1.id) == [c, b, a]

      assert [entry] = ServiceWallets.list_entries(org.id, limit: 1, offset: 1)
      assert entry.id == b
      assert entry.recorded_by.email == operator.email
      assert ServiceWallets.count_entries(org.id) == 3
    end

    test "one organization never sees another's" do
      operator = superadmin_fixture()
      {a, b} = {organization_fixture(), organization_fixture()}
      top_up!(operator, b, "7000")

      in_org(a, fn ->
        assert ServiceWallets.list_entries(a.id) == []
        assert ServiceWallets.count_entries(a.id) == 0
        assert equal?(ServiceWallets.balance(a.id), 0)
      end)
    end
  end

  describe "what is refused" do
    test "a top-up that isn't whole rupiah from 1 to 1.000.000.000" do
      operator = superadmin_fixture()
      org = organization_fixture()

      for amount <- ["0", "-1", "1500.50", "1000000001", "", "abc", nil] do
        assert {:error, %Ecto.Changeset{} = changeset} =
                 ServiceWallets.top_up(operator, org.id, %{"amount" => amount})

        assert changeset.errors[:amount], "accepted #{inspect(amount)}"
      end

      assert nothing_recorded?(org)
      assert equal?(top_up!(operator, org, "1000000000").amount, 1_000_000_000)
    end

    test "a correction of 0, of part of a rupiah, too large, or without a reason" do
      operator = superadmin_fixture()
      org = organization_fixture()

      for amount <- ["0", "1500.50", "-1000000001"] do
        assert {:error, changeset} =
                 ServiceWallets.correct(operator, org.id, %{"amount" => amount, "note" => "x"})

        assert changeset.errors[:amount], "accepted #{amount}"
      end

      assert {:error, changeset} =
               ServiceWallets.correct(operator, org.id, %{"amount" => "1000", "note" => "   "})

      assert "isi alasan koreksi" in errors_on(changeset).note
      assert nothing_recorded?(org)
    end

    test "a note above 255 characters" do
      org = organization_fixture()
      attrs = %{"amount" => "1000", "note" => String.duplicate("a", 256)}

      assert {:error, changeset} = ServiceWallets.top_up(superadmin_fixture(), org.id, attrs)
      assert changeset.errors[:note]
    end

    test "a top-up for an organization that isn't active; a correction isn't" do
      operator = superadmin_fixture()

      for status <- ~w(pending suspended rejected) do
        org = organization_fixture(status: status)

        assert ServiceWallets.top_up(operator, org.id, %{"amount" => "1000"}) ==
                 {:error, :not_active}

        assert nothing_recorded?(org)

        assert {:ok, _} =
                 ServiceWallets.correct(operator, org.id, %{"amount" => "1000", "note" => "sisa"})
      end
    end

    test "anyone but the platform operator, whatever their session says" do
      org = default_org()
      cashier = user_fixture()
      {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
      attrs = %{"amount" => "1000", "note" => "x"}

      for user <- [cashier, admin, %{admin | role: "superadmin"}] do
        assert ServiceWallets.top_up(user, org.id, attrs) == {:error, :not_platform_admin}
        assert ServiceWallets.correct(user, org.id, attrs) == {:error, :not_platform_admin}
        assert ServiceWallets.list_wallets(user) == {:error, :not_platform_admin}

        assert ServiceWallets.get_organization(user, org.id) ==
                 {:error, :not_platform_admin}
      end

      assert nothing_recorded?(org)
    end

    test "an organization that doesn't exist" do
      operator = superadmin_fixture()
      attrs = %{"amount" => "1000", "note" => "x"}

      for id <- [999_999_999, "999999999", "abc", "", nil, -1, "99999999999999999999"] do
        assert ServiceWallets.top_up(operator, id, attrs) == {:error, :not_found}
        assert ServiceWallets.correct(operator, id, attrs) == {:error, :not_found}
        assert ServiceWallets.get_organization(operator, id) == {:error, :not_found}
      end
    end
  end

  describe "list_wallets/2" do
    test "lists active organizations, and others only once they have entries" do
      operator = superadmin_fixture()
      word = word()
      empty = organization_fixture(name: "B #{word}")
      suspended = organization_fixture(name: "A #{word}", status: "suspended")

      assert listed(operator, word) == [{empty.id, 0}]

      {:ok, _} =
        ServiceWallets.correct(operator, suspended.id, %{"amount" => "4000", "note" => "sisa"})

      assert listed(operator, " #{word} ") == [{suspended.id, 4000}, {empty.id, 0}]
    end

    test "% in the search is text" do
      operator = superadmin_fixture()
      word = word()
      org = organization_fixture(name: "#{word} 50% Toko")
      organization_fixture(name: "#{word} 50 Toko")

      assert listed(operator, "#{word} 50%") == [{org.id, 0}]
    end
  end

  test "get_organization/2 takes an integer or its text" do
    operator = superadmin_fixture()
    org = organization_fixture()

    for id <- [org.id, "#{org.id}"] do
      assert {:ok, found} = ServiceWallets.get_organization(operator, id)
      assert found.id == org.id
    end
  end

  test "subscribers hear of a change, not of a refusal" do
    operator = superadmin_fixture()
    org = organization_fixture()
    ServiceWallets.subscribe(org.id)

    {:error, _} = ServiceWallets.top_up(operator, org.id, %{"amount" => "0"})
    refute_received {:service_wallet_changed, _}

    top_up!(operator, org, "1000")
    id = org.id
    assert_received {:service_wallet_changed, ^id}
  end
end
