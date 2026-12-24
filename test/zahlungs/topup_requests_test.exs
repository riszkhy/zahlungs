defmodule Zahlungs.TopupRequestsTest do
  # Not async: the operator's accounts are one list for the whole platform.
  use Zahlungs.DataCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.StoresFixtures
  import Zahlungs.TopupRequestsFixtures

  import ExUnit.CaptureLog

  alias Zahlungs.{Accounts, Repo, ServiceWallets, StubS3, TopupAccounts, TopupRequests}
  alias Zahlungs.TopupRequests.Proofs

  @jpeg <<0xFF, 0xD8, 0xFF, 0xE0>> <> "bukti"
  @account %{
    "bank_name" => "Bank Contoh",
    "account_number" => "1234567890",
    "account_holder" => "Pengelola Contoh"
  }

  setup do
    org = default_org()
    operator = superadmin_fixture()
    topup_account_fixture(operator)
    %{org: org, operator: operator, admin: admin()}
  end

  defp admin do
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    admin
  end

  defp other_admin do
    org = organization_fixture()
    {org, in_org(org, fn -> admin_in(store_fixture()) end)}
  end

  defp admin_in(store) do
    {:ok, admin} = Accounts.set_user_role(user_fixture(store_id: store.id), "admin")
    admin
  end

  defp submit(admin, amount \\ "1000000", note \\ nil, proof \\ @jpeg),
    do: TopupRequests.submit(admin, %{"amount" => amount, "note" => note}, proof, shown_account())

  defp submit!(admin, amount \\ "1000000") do
    {:ok, request} = submit(admin, amount)
    request
  end

  defp files(org) do
    case File.ls(Path.dirname(Proofs.path(org.id, "x"))) do
      {:ok, names} -> names
      {:error, :enoent} -> []
    end
  end

  defp balance?(org, number), do: Decimal.equal?(ServiceWallets.balance(org.id), number)

  defp status(org, request) do
    Enum.find(TopupRequests.list_for(org.id), &(&1.id == request.id)).status
  end

  describe "with proofs in S3" do
    setup do: StubS3.turn_on()

    defp key(org, request), do: "topup_proofs/#{org.id}/#{request.proof}"

    test "the proof is in the bucket", ctx do
      request = submit!(ctx.admin)
      assert StubS3.objects() == %{key(ctx.org, request) => @jpeg}
    end

    test "S3 down: no request", ctx do
      StubS3.fail(:put)
      capture_log(fn -> assert submit(ctx.admin) == {:error, :storage} end)
      assert TopupRequests.list_for(ctx.org.id) == []
      assert files(ctx.org) == []
    end

    test "a refusal inside the transaction takes the proof away again", ctx do
      Repo.update!(Ecto.Changeset.change(ctx.org, status: "suspended"))
      assert submit(ctx.admin) == {:error, :not_active}

      assert [{:put, key}, {:delete, key}] = StubS3.requests()
      assert StubS3.objects() == %{}
      assert files(ctx.org) == []
    end

    test "with too many waiting nothing is uploaded", ctx do
      for _ <- 1..TopupRequests.max_pending(), do: submit!(ctx.admin)
      before = StubS3.requests()

      assert submit(ctx.admin) == {:error, :too_many}
      assert StubS3.requests() == before
    end

    test "a proof only S3 has opens for those who may see it, and nobody else asks", ctx do
      request = submit!(ctx.admin)
      path = Proofs.path(ctx.org.id, request.proof)
      File.rm!(path)
      before = StubS3.requests()

      {_other, stranger} = other_admin()
      assert TopupRequests.proof(stranger, request.id) == {:error, :not_found}
      assert TopupRequests.proof(user_fixture(), request.id) == {:error, :not_found}
      assert StubS3.requests() == before

      StubS3.fail(:get)

      capture_log(fn ->
        assert TopupRequests.proof(ctx.admin, request.id) == {:error, :storage}
      end)

      StubS3.work(:get)
      assert TopupRequests.proof(ctx.operator, request.id) == {:ok, path, "image/jpeg"}
      assert File.read!(path) == @jpeg
    end
  end

  describe "submit/4" do
    test "keeps the request, the account as it was, and the proof", ctx do
      {:ok, request} = submit(ctx.admin, "1000000", "  dari kas  ")

      assert request.status == "pending"
      assert request.organization_id == ctx.org.id
      assert request.requested_by_id == ctx.admin.id
      assert request.note == "dari kas"
      assert Decimal.equal?(request.amount, 1_000_000)
      assert File.read!(Proofs.path(ctx.org.id, request.proof)) == @jpeg

      changed = %{@account | "bank_name" => "Bank Lain"}
      {:ok, _} = TopupAccounts.update(ctx.operator, shown_account().id, changed)

      assert [%{transfer_to: "Bank Contoh 1234567890 a.n. Pengelola Contoh"}] =
               TopupRequests.list_for(ctx.org.id)

      assert balance?(ctx.org, 0)
    end

    test "refuses a wrong amount, note or proof, and leaves no file", ctx do
      for amount <- ["0", "-1", "1500.50", "1000000001", "", nil] do
        assert {:error, %Ecto.Changeset{} = changeset} = submit(ctx.admin, amount)
        assert changeset.errors[:amount], "accepted #{inspect(amount)}"
      end

      assert {:error, changeset} = submit(ctx.admin, "1000", String.duplicate("a", 201))
      assert changeset.errors[:note]

      assert submit(ctx.admin, "1000", nil, nil) == {:error, :proof_required}
      assert submit(ctx.admin, "1000", nil, "%PDF-1.7") == {:error, :invalid_image}

      big = @jpeg <> :binary.copy("a", 2_000_000)
      assert submit(ctx.admin, "1000", nil, big) == {:error, :too_large}

      assert files(ctx.org) == []
      assert TopupRequests.count_for(ctx.org.id) == 0
    end

    test "is refused while there is no account to transfer to", ctx do
      shown = shown_account()
      {:ok, _} = TopupAccounts.set_active(ctx.operator, shown.id, false)

      for account <- [nil, shown] do
        assert TopupRequests.submit(ctx.admin, %{"amount" => "1000"}, @jpeg, account) ==
                 {:error, :no_account}
      end

      assert files(ctx.org) == []
    end

    test "is for the admin of an active organization, by the database", ctx do
      cashier = user_fixture()

      for user <- [cashier, %{cashier | role: "admin"}, ctx.operator] do
        assert submit(user) == {:error, :not_admin}
      end

      {other, _} = other_admin()
      {:ok, request} = submit(%{ctx.admin | organization_id: other.id})
      assert request.organization_id == ctx.org.id

      ctx.org |> Ecto.Changeset.change(status: "suspended") |> Repo.update!()
      assert submit(ctx.admin) == {:error, :not_active}
      assert length(files(ctx.org)) == 1
    end

    test "needs the account that was transferred to", ctx do
      assert TopupRequests.submit(ctx.admin, %{"amount" => "1000"}, @jpeg, nil) ==
               {:error, :account_required}

      assert files(ctx.org) == []
    end

    test "names the account the admin was shown, also one turned off since", ctx do
      shown = shown_account()
      another_topup_account_fixture(ctx.operator)
      {:ok, _} = TopupAccounts.set_active(ctx.operator, shown.id, false)

      assert {:ok, request} =
               TopupRequests.submit(ctx.admin, %{"amount" => "1000"}, <<0xFF, 0xD8, 0xFF>>, shown)

      assert request.transfer_to == "Bank Contoh 1234567890 a.n. Pengelola Contoh"
    end

    test "at most three wait at a time", ctx do
      [first, _, _] = for _ <- 1..3, do: submit!(ctx.admin)
      assert submit(ctx.admin) == {:error, :too_many}
      assert length(files(ctx.org)) == 3

      {:ok, _} = TopupRequests.reject(ctx.operator, first.id, "uang belum masuk")
      assert {:ok, _} = submit(ctx.admin)
    end
  end

  describe "approve/4" do
    test "adds the money once, with an entry that names the request", ctx do
      request = submit!(ctx.admin)
      assert {:ok, approved} = TopupRequests.approve(ctx.operator, request.id, "1000000", "")

      assert approved.status == "approved"
      assert approved.decided_by_id == ctx.operator.id
      assert approved.decided_at

      assert [entry] = ServiceWallets.list_entries(ctx.org.id)
      assert entry.id == approved.entry_id
      assert entry.kind == "topup"
      assert entry.note =~ "Pengajuan ##{request.id}"
      assert balance?(ctx.org, 1_000_000)

      for id <- [request.id, "#{request.id}"] do
        assert TopupRequests.approve(ctx.operator, id, "1000000", "") == {:error, :not_pending}
        assert TopupRequests.reject(ctx.operator, id, "x") == {:error, :not_pending}
      end

      assert TopupRequests.cancel(ctx.admin, request.id) == {:error, :not_pending}
      assert balance?(ctx.org, 1_000_000)
    end

    test "nothing after a rejection or a cancellation", ctx do
      rejected = submit!(ctx.admin)
      {:ok, _} = TopupRequests.reject(ctx.operator, rejected.id, " uang belum masuk ")
      cancelled = submit!(ctx.admin)
      {:ok, _} = TopupRequests.cancel(ctx.admin, "#{cancelled.id}")

      for request <- [rejected, cancelled] do
        assert TopupRequests.approve(ctx.operator, request.id, "1000000", "") ==
                 {:error, :not_pending}
      end

      assert [%{status: "cancelled"}, %{status: "rejected", decision_note: "uang belum masuk"}] =
               TopupRequests.list_for(ctx.org.id)

      assert balance?(ctx.org, 0)
    end

    test "another amount needs a reason, and leaves the asked one as it was", ctx do
      request = submit!(ctx.admin)

      for reason <- ["", "  ", nil] do
        assert TopupRequests.approve(ctx.operator, request.id, "450000", reason) ==
                 {:error, :reason_required}
      end

      assert {:ok, _} =
               TopupRequests.approve(ctx.operator, request.id, "450000", "yang masuk segitu")

      assert [shown] = TopupRequests.list_for(ctx.org.id)
      assert Decimal.equal?(shown.amount, 1_000_000)
      assert Decimal.equal?(shown.entry.amount, 450_000)
      assert shown.decision_note == "yang masuk segitu"
      assert balance?(ctx.org, 450_000)
    end

    test "a wrong amount or a reason too long leaves it waiting", ctx do
      request = submit!(ctx.admin)

      for amount <- ["0", "-5", "1.5", "", "1000000001"] do
        assert {:error, %Ecto.Changeset{}} =
                 TopupRequests.approve(ctx.operator, request.id, amount, "x")
      end

      long = String.duplicate("a", 201)

      assert {:error, %Ecto.Changeset{}} =
               TopupRequests.approve(ctx.operator, request.id, "1000000", long)

      assert {:error, %Ecto.Changeset{}} = TopupRequests.reject(ctx.operator, request.id, long)
      assert status(ctx.org, request) == "pending"
      assert balance?(ctx.org, 0)
    end

    test "a suspended organization can only be refused", ctx do
      request = submit!(ctx.admin)
      ctx.org |> Ecto.Changeset.change(status: "suspended") |> Repo.update!()

      assert TopupRequests.approve(ctx.operator, request.id, "1000000", "") ==
               {:error, :not_active}

      assert status(ctx.org, request) == "pending"
      assert {:ok, _} = TopupRequests.reject(ctx.operator, request.id, "usaha ditangguhkan")
    end

    test "rejecting needs a reason", ctx do
      request = submit!(ctx.admin)
      assert TopupRequests.reject(ctx.operator, request.id, " ") == {:error, :reason_required}
      assert status(ctx.org, request) == "pending"
    end
  end

  describe "who may do what" do
    test "only the operator decides, whatever the session says", ctx do
      request = submit!(ctx.admin)

      for user <- [ctx.admin, %{ctx.admin | role: "superadmin"}, user_fixture()] do
        denied = {:error, :not_platform_admin}
        assert TopupRequests.approve(user, request.id, "1000000", "") == denied
        assert TopupRequests.reject(user, request.id, "x") == denied
        assert TopupRequests.list_pending(user) == denied
        assert TopupRequests.get_request(user, request.id) == denied
      end

      assert balance?(ctx.org, 0)
    end

    test "another organization's admin neither cancels nor sees it", ctx do
      request = submit!(ctx.admin)
      {other, stranger} = other_admin()

      assert TopupRequests.cancel(stranger, request.id) == {:error, :not_found}
      assert TopupRequests.proof(stranger, request.id) == {:error, :not_found}

      # Not even with a session that names the organization.
      liar = %{stranger | organization_id: ctx.org.id}
      assert TopupRequests.proof(liar, request.id) == {:error, :not_found}
      assert TopupRequests.cancel(liar, request.id) == {:error, :not_found}

      assert TopupRequests.list_for(other.id) == []
      assert TopupRequests.cancel(user_fixture(), request.id) == {:error, :not_admin}
    end

    test "the proof opens for its admin and the operator", ctx do
      request = submit!(ctx.admin)
      path = Proofs.path(ctx.org.id, request.proof)

      for user <- [ctx.admin, ctx.operator],
          do: assert(TopupRequests.proof(user, "#{request.id}") == {:ok, path, "image/jpeg"})

      assert TopupRequests.proof(user_fixture(), request.id) == {:error, :not_found}

      File.rm!(path)
      assert TopupRequests.proof(ctx.admin, request.id) == {:error, :not_found}
    end

    test "an id that isn't one is not found", ctx do
      for id <- ["abc", "", nil, -1, 999_999_999, "99999999999999999999"] do
        missing = {:error, :not_found}
        assert TopupRequests.cancel(ctx.admin, id) == missing
        assert TopupRequests.proof(ctx.operator, id) == missing
        assert TopupRequests.get_request(ctx.operator, id) == missing
        assert TopupRequests.approve(ctx.operator, id, "1000", "") == missing
        assert TopupRequests.reject(ctx.operator, id, "x") == missing
      end
    end
  end

  test "the operator's list is oldest first, waiting ones only, across organizations", ctx do
    first = submit!(ctx.admin)
    {other, stranger} = other_admin()
    second = submit!(stranger, "2000")
    done = submit!(ctx.admin)
    {:ok, _} = TopupRequests.reject(ctx.operator, done.id, "x")

    {:ok, requests} = TopupRequests.list_pending(ctx.operator)
    mine = Enum.filter(requests, &(&1.organization_id in [ctx.org.id, other.id]))

    assert Enum.map(mine, & &1.id) == [first.id, second.id]
    assert hd(mine).organization.name == ctx.org.name
    assert hd(mine).requested_by.email == ctx.admin.email
  end

  test "an organization's list is newest first and paged", ctx do
    [a, b, c] = for _ <- 1..3, do: submit!(ctx.admin).id
    assert ctx.org.id |> TopupRequests.list_for() |> Enum.map(& &1.id) == [c, b, a]
    assert [%{id: ^b}] = TopupRequests.list_for(ctx.org.id, limit: 1, offset: 1)
    assert TopupRequests.count_for(ctx.org.id) == 3
  end

  test "both sides hear of changes; the balance only moves on an approval", ctx do
    id = ctx.org.id
    request = submit!(ctx.admin)

    TopupRequests.subscribe(:all)
    TopupRequests.subscribe(id)
    ServiceWallets.subscribe(id)

    {:error, _} = TopupRequests.reject(ctx.operator, request.id, "")
    {:error, _} = submit(ctx.admin, "0")
    refute_received {:topup_requests_changed, _}

    other = submit!(ctx.admin)
    assert_received {:topup_requests_changed, ^id}
    assert_received {:topup_requests_changed, ^id}

    {:ok, _} = TopupRequests.reject(ctx.operator, other.id, "x")
    assert_received {:topup_requests_changed, ^id}
    refute_received {:service_wallet_changed, _}

    {:ok, _} = TopupRequests.approve(ctx.operator, request.id, "1000000", "")
    assert_received {:service_wallet_changed, ^id}
  end
end
