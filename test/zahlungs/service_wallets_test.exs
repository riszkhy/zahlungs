defmodule Zahlungs.ServiceWalletsTest do
  # Not async: new wallets take gap locks the sandbox holds until the test ends.
  use Zahlungs.DataCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.ServicesFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{Accounts, ServiceWallets}
  alias Zahlungs.Organizations.Organization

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

  describe "follow/2" do
    setup do
      org = default_org()
      assign_account(default_store(), deposit_account_fixture())
      user = user_on_shift_fixture()
      service = service_fixture(user, service_product_fixture(%{name: "Pulsa Contoh"}))
      service = change!(service, source: "central", cost: Decimal.new("10400"))
      %{org: org, service: service, operator: superadmin_fixture()}
    end

    defp change!(service, changes),
      do: service |> Ecto.Changeset.change(changes) |> Repo.update!()

    defp follow(service, org) do
      Repo.transaction(fn ->
        case ServiceWallets.follow(service, org.id) do
          {:ok, service} -> service
          {:error, reason} -> Repo.rollback(reason)
        end
      end)
    end

    # Oldest first, as {kind, amount, balance_after}.
    defp moves(org) do
      for e <- Enum.reverse(ServiceWallets.list_entries(org.id)),
          do: {e.kind, Decimal.to_integer(e.amount), Decimal.to_integer(e.balance_after)}
    end

    test "cuts harga usaha once, with the service named", ctx do
      top_up!(ctx.operator, ctx.org, "10400")
      assert {:ok, charged} = follow(ctx.service, ctx.org)
      assert charged.wallet_charged
      assert {:ok, _} = follow(charged, ctx.org)

      assert moves(ctx.org) == [{"topup", 10_400, 10_400}, {"service", -10_400, 0}]
      [entry | _] = ServiceWallets.list_entries(ctx.org.id)
      assert entry.note == "#{ctx.service.code} · Pulsa Contoh"
      assert entry.service_transaction_id == ctx.service.id
      assert entry.recorded_by_id == nil
    end

    test "a rupiah short is refused, changing nothing", ctx do
      top_up!(ctx.operator, ctx.org, "10399")
      assert follow(ctx.service, ctx.org) == {:error, :insufficient_balance}
      assert moves(ctx.org) == [{"topup", 10_399, 10_399}]
      assert equal?(ServiceWallets.balance(ctx.org.id), 10_399)
    end

    test "gives it back once when the service fails, and cuts again if that is turned round",
         ctx do
      top_up!(ctx.operator, ctx.org, "10400")
      {:ok, service} = follow(ctx.service, ctx.org)
      {:ok, service} = service |> change!(status: "failed") |> follow(ctx.org)
      refute service.wallet_charged
      {:ok, service} = follow(service, ctx.org)
      assert equal?(ServiceWallets.balance(ctx.org.id), 10_400)

      # The balance went elsewhere meanwhile: the service was served, so it is owed.
      {:ok, _} =
        ServiceWallets.correct(ctx.operator, ctx.org.id, %{"amount" => "-10000", "note" => "uji"})

      {:ok, service} = service |> change!(status: "success") |> follow(ctx.org)
      {:ok, _} = service |> change!(status: "failed") |> follow(ctx.org)

      assert moves(ctx.org) == [
               {"topup", 10_400, 10_400},
               {"service", -10_400, 0},
               {"service_return", 10_400, 10_400},
               {"correction", -10_000, 400},
               {"service", -10_400, -10_000},
               {"service_return", 10_400, 400}
             ]

      assert equal?(ServiceWallets.balance(ctx.org.id), 400)
    end

    test "a service of the organization's own account never touches it", ctx do
      own = change!(ctx.service, source: "own")
      assert {:ok, same} = follow(own, ctx.org)
      refute same.wallet_charged
      assert moves(ctx.org) == []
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

  describe "a low balance" do
    defp central(org) do
      Repo.update_all(where(Organization, id: ^org.id), set: [service_source: "central"])
      org
    end

    defp admin_fixture_of(org) do
      in_org(org, fn ->
        {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
        admin
      end)
    end

    defp limit(org), do: Decimal.to_integer(Decimal.round(ServiceWallets.warning(org.id).limit))

    test "the level, at and around the limit" do
      org = %Organization{
        service_source: "central",
        status: "active",
        low_balance_limit: Decimal.new(100_000)
      }

      level = fn org, n -> ServiceWallets.level(org, Decimal.new(n)) end

      assert level.(org, 100_000) == nil
      assert level.(org, 99_999) == :low
      assert level.(org, 1) == :low
      assert level.(org, 0) == :empty
      assert level.(org, -5_000) == :empty

      zero = %{org | low_balance_limit: Decimal.new(0)}
      assert level.(zero, 1) == nil
      assert level.(zero, 0) == :empty

      assert level.(%{org | service_source: "own"}, 0) == nil
      assert level.(%{org | status: "suspended"}, 0) == nil
    end

    test "an organization starts at 100.000 and is warned below it" do
      org = organization_fixture()
      assert %{central?: false, level: nil} = ServiceWallets.warning(org.id)
      assert limit(org) == 100_000

      central(org)
      assert %{central?: true, level: :empty} = ServiceWallets.warning(org.id)
      top_up!(superadmin_fixture(), org, "80000")
      assert %{level: :low, balance: balance} = ServiceWallets.warning(org.id)
      assert equal?(balance, 80_000)
    end

    test "an admin sets their own organization's limit, no other's" do
      org = central(organization_fixture())
      other = organization_fixture()
      top_up!(superadmin_fixture(), org, "150000")
      ServiceWallets.subscribe(org.id)
      id = org.id

      assert {:ok, %Organization{id: ^id}} =
               ServiceWallets.set_low_limit(admin_fixture_of(org), "250000")

      assert_received {:service_wallet_changed, ^id}
      assert limit(org) == 250_000
      assert limit(other) == 100_000
      assert %{level: :low} = ServiceWallets.warning(id)
      assert equal?(ServiceWallets.balance(id), 150_000)
    end

    test "refuses anyone but an admin, by the role in the database" do
      org = default_org()
      demoted = admin_fixture_of(org)
      Repo.update_all(where(Accounts.User, id: ^demoted.id), set: [role: "cashier"])

      for user <- [user_fixture(), demoted, superadmin_fixture()],
          do: assert(ServiceWallets.set_low_limit(user, "5000") == {:error, :not_admin})

      assert limit(org) == 100_000
    end

    test "refuses amounts that are no limit" do
      org = default_org()
      admin = admin_fixture_of(org)

      for amount <- ["-1", "10.5", "1000000001", "", nil, "abc"] do
        assert {:error, %Ecto.Changeset{errors: [low_balance_limit: _]}} =
                 ServiceWallets.set_low_limit(admin, amount)
      end

      assert limit(org) == 100_000

      for amount <- ["0", "1000000000"],
          do: assert({:ok, _} = ServiceWallets.set_low_limit(admin, amount))

      assert limit(org) == 1_000_000_000
    end

    test "the operator's list tags, filters and counts" do
      operator = superadmin_fixture()
      {:ok, before} = ServiceWallets.count_low(operator)
      word = word()
      low = central(organization_fixture(name: "A #{word}"))
      empty = central(organization_fixture(name: "B #{word}"))
      enough = central(organization_fixture(name: "C #{word}"))
      own = organization_fixture(name: "D #{word}")
      suspended = central(organization_fixture(name: "E #{word}"))
      top_up!(operator, low, "99999")
      top_up!(operator, enough, "100000")
      top_up!(operator, suspended, "1")
      Repo.update_all(where(Organization, id: ^suspended.id), set: [status: "suspended"])

      levels = fn opts ->
        {:ok, rows} = ServiceWallets.list_wallets(operator, opts)
        Enum.map(rows, &{&1.organization.id, &1.level})
      end

      assert levels.(search: word) ==
               [{low.id, :low}, {empty.id, :empty}, {enough.id, nil}] ++
                 [{own.id, nil}, {suspended.id, nil}]

      assert levels.(search: word, low_only: true) == [{empty.id, :empty}, {low.id, :low}]
      assert levels.(search: "A #{word}", low_only: true) == [{low.id, :low}]
      assert ServiceWallets.count_low(operator) == {:ok, before + 2}

      for user <- [user_fixture(), admin_fixture_of(default_org())],
          do: assert(ServiceWallets.count_low(user) == {:error, :not_platform_admin})
    end

    test "the operator's filter follows the same rule at every edge" do
      operator = superadmin_fixture()
      word = word()

      for {balance, limit} <- [{1, 0}, {0, 0}, {-1, 0}, {0, 5}, {-5, 5}, {4, 5}, {5, 5}, {6, 5}] do
        org = central(organization_fixture(name: "#{word} #{balance} #{limit}"))
        Repo.update_all(where(Organization, id: ^org.id), set: [low_balance_limit: limit])
        top_up!(operator, org, "10")

        attrs = %{"amount" => "#{balance - 10}", "note" => "uji"}
        {:ok, _} = ServiceWallets.correct(operator, org.id, attrs)
      end

      {:ok, all} = ServiceWallets.list_wallets(operator, search: word)
      {:ok, low} = ServiceWallets.list_wallets(operator, search: word, low_only: true)
      names = fn rows -> rows |> Enum.map(& &1.organization.name) |> Enum.sort() end
      assert length(low) == 5
      assert names.(low) == names.(Enum.filter(all, & &1.level))
    end
  end
end
