defmodule ZahlungsWeb.PlatformLive.DepositsTest do
  @moduledoc """
  The platform operator's pages for an organization's deposit accounts and the
  stores that sell from them.
  """
  use ZahlungsWeb.ConnCase, async: true

  import Zahlungs.AccountsFixtures
  import Zahlungs.ServicesFixtures
  import Zahlungs.StoresFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Accounts, Deposits, Stores}
  alias Zahlungs.Services.Provider.Sbi.StubClient
  alias ZahlungsWeb.PlatformLive.Deposits, as: Page

  setup do
    org = default_org()
    %{org: org, store: default_store(), operator: superadmin_fixture()}
  end

  defp list(ctx, org \\ nil),
    do: mount_live(Page, ctx.operator, params: %{"id" => "#{(org || ctx.org).id}"})

  defp edit(ctx, account_id) do
    params = %{"id" => "#{ctx.org.id}", "account_id" => "#{account_id}"}
    mount_live(Page, ctx.operator, action: :edit, params: params)
  end

  # The page's text on one line, without tags.
  defp text(socket) do
    socket |> html() |> String.replace(~r/<[^>]*>/, " ") |> String.replace(~r/\s+/, " ")
  end

  # Back from the operator's process, which has no organization.
  defp account!(ctx, account), do: in_org(ctx.org, fn -> Deposits.get_account!(account.id) end)

  defp account_of(ctx),
    do: in_org(ctx.org, fn -> Stores.get_store!(ctx.store.id).deposit_account_id end)

  defp sbi_account do
    credentials = %{"member_id" => "MM77", "pin" => "4321", "password" => "kata-sandi-contoh"}
    api_account_fixture(%{provider: "sbi", credentials: credentials})
  end

  test "is for the operator only", ctx do
    account = deposit_account_fixture(%{name: "Konter Contoh"})
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    cashier = user_fixture()
    list = "/platform/balances/#{ctx.org.id}/deposits"

    for path <- [list, "#{list}/#{account.id}"] do
      assert build_conn() |> get(path) |> redirected_to() == "/users/log_in"

      for user <- [admin, cashier] do
        assert build_conn() |> log_in_user(user) |> get(path) |> redirected_to() == "/"
      end

      assert build_conn() |> log_in_user(ctx.operator) |> get(path) |> html_response(200) =~
               "Konter Contoh"
    end
  end

  test "lists accounts and stores, without a way to add one", ctx do
    manual = deposit_account_fixture(%{name: "A Contoh"})
    deposit_account_fixture(%{name: "B Contoh", active: false})
    api_account_fixture(%{name: "C Contoh"})
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    topup = %{"amount" => "500000", "source" => "outside"}
    {:ok, _} = Deposits.record_topup(admin, manual, topup)
    assign_account(ctx.store, manual)

    socket = list(ctx)
    page = text(socket)
    assert page =~ ~r/A Contoh Aktif Manual · dipakai 1 toko Rp 500\.000/
    assert page =~ ~r/B Contoh Nonaktif Manual · belum dipakai toko Rp 0/
    assert page =~ ~r/C Contoh Aktif API · belum dipakai toko Rp 0/
    assert page =~ ctx.store.name
    assert html(socket) =~ ~s(/platform/balances/#{ctx.org.id}/deposits/#{manual.id})
    refute page =~ "Akun baru"

    assert ctx |> list(organization_fixture()) |> text() =~
             "Usaha ini tidak punya akun deposit sendiri."
  end

  test "saves an account and never shows its secrets", ctx do
    account = sbi_account()
    taken = deposit_account_fixture()
    socket = edit(ctx, account.id)

    assert html(socket) =~ ~s(value="MM77")
    assert html(socket) =~ "tersimpan"

    typed = %{
      "name" => taken.name,
      "mode" => "api",
      "provider" => "sbi",
      "active" => "true",
      "credentials" => %{"member_id" => "MM88", "pin" => "9876", "password" => ""}
    }

    refused = event(socket, "save", %{"account" => typed})
    assert live_redirect(refused) == nil
    assert html(refused) =~ ~s(value="MM88")

    for page <- [socket, refused, event(socket, "validate", %{"account" => typed})],
        secret <- ["4321", "9876", "kata-sandi-contoh"] do
      refute html(page) =~ secret
      refute inspect(Map.drop(page.assigns, [:account])) =~ secret
    end

    saved = event(socket, "save", %{"account" => %{typed | "name" => "Pusat Contoh"}})
    assert flash(saved, :info) == "Akun deposit Pusat Contoh disimpan."
    assert live_redirect(saved) == "/platform/balances/#{ctx.org.id}/deposits"

    assert {:ok, _, credentials} = ctx |> account!(account) |> Deposits.provider()

    assert credentials == %{
             "member_id" => "MM88",
             "pin" => "9876",
             "password" => "kata-sandi-contoh"
           }
  end

  test "missing credentials are named", ctx do
    account = deposit_account_fixture()
    params = %{"name" => account.name, "mode" => "api", "provider" => "sbi"}
    socket = ctx |> edit(account.id) |> event("save", %{"account" => params})

    assert html(socket) =~ "lengkapi kredensial penyedia"
    assert account!(ctx, account).mode == "manual"
  end

  test "an account is turned off", ctx do
    account = deposit_account_fixture()
    socket = edit(ctx, account.id)

    assert text(socket) =~
             "Selama nonaktif, toko yang memakai akun ini tidak bisa menjual layanan."

    params = %{"name" => account.name, "mode" => "manual", "active" => "false"}
    event(socket, "save", %{"account" => params})
    refute account!(ctx, account).active
  end

  test "the callback URL and the saved hint follow the chosen provider", ctx do
    account = api_account_fixture()
    socket = edit(ctx, account.id)
    assert html(socket) =~ "/api/ppob/callback/#{account.callback_token}"
    assert html(socket) =~ "Secret callback"
    assert html(socket) =~ "tersimpan"

    params = %{"name" => account.name, "mode" => "api", "provider" => "sbi"}
    rendered = socket |> event("validate", %{"account" => params}) |> html()
    assert rendered =~ "/api/ppob/callback<"
    refute rendered =~ account.callback_token
    # The fake provider's secret is no SBI credential.
    refute rendered =~ "tersimpan"

    manual =
      socket |> event("validate", %{"account" => %{params | "mode" => "manual"}}) |> html()

    refute manual =~ "/api/ppob/callback"
    refute manual =~ "Password"
  end

  test "SBI's member ID is plain text; PIN and password are left to the browser", ctx do
    rendered = ctx |> edit(sbi_account().id) |> html()

    assert rendered =~ ~r/<input type="text"[^>]*name="account\[credentials\]\[member_id\]"/

    for key <- ["pin", "password"] do
      assert rendered =~
               ~r/<input type="password"[^>]*name="account\[credentials\]\[#{key}\]"[^>]*phx-update="ignore"/
    end
  end

  test "the stored connection is tested only when asked", ctx do
    manual = deposit_account_fixture()
    account = sbi_account()
    refute ctx |> edit(manual.id) |> text() =~ "Tes koneksi"

    socket = edit(ctx, account.id)
    assert text(socket) =~ "Tes koneksi"
    refute text(socket) =~ "Terhubung"

    StubClient.expect("balance", {:ok, 200, %{"data" => %{"saldo" => 2_450_000}}})
    assert socket |> event("check") |> text() =~ "Terhubung. Saldo Rp 2.450.000."

    StubClient.expect("balance", {:error, :timeout})
    socket = event(socket, "check")
    assert text(socket) =~ "SBI tidak menjawab."

    # What is typed now isn't what was tested.
    typed = event(socket, "validate", %{"account" => %{"name" => "Baru"}})
    refute text(typed) =~ "SBI tidak menjawab."
  end

  test "gives a store another account", ctx do
    [first, second] = for name <- ["A", "B"], do: deposit_account_fixture(%{name: name <> " Uji"})
    socket = list(ctx)

    assign = fn socket, account_id ->
      event(socket, "assign", %{"store_id" => "#{ctx.store.id}", "account_id" => account_id})
    end

    socket = assign.(socket, "#{first.id}")
    assert flash(socket, :info) == "Akun deposit A Uji disimpan untuk #{ctx.store.name}."
    assert account_of(ctx) == first.id
    assert text(socket) =~ "A Uji Aktif Manual · dipakai 1 toko"

    # Turned off while the store uses it: still shown as its choice.
    {:ok, _} =
      Deposits.Desk.update_account(ctx.operator, ctx.org.id, first.id, %{"active" => "false"})

    rendered = ctx |> list() |> html()
    assert rendered =~ ~r/<option selected[^>]*value="#{first.id}"[^>]*>A Uji \(nonaktif\)/

    socket = assign.(socket, "#{second.id}")
    assert account_of(ctx) == second.id
    refused = assign.(socket, "#{first.id}")
    assert flash(refused, :error) == "Akun itu sudah nonaktif. Pilih yang lain."

    socket = assign.(socket, "")
    assert flash(socket, :info) == "#{ctx.store.name} tidak memakai akun deposit lagi."
    assert account_of(ctx) == nil
  end

  test "the member ID is there again after choosing another provider and back", ctx do
    account = sbi_account()

    params = %{"name" => account.name, "mode" => "api"}
    # The browser sends the inputs that were there when the provider was chosen.
    shown = %{"member_id" => "MM77", "pin" => "", "password" => ""}
    away = Map.merge(params, %{"provider" => "", "credentials" => shown})

    back =
      ctx
      |> edit(account.id)
      |> event("validate", %{"account" => away})
      |> event("validate", %{"account" => Map.put(params, "provider", "sbi")})

    assert html(back) =~ ~s(value="MM77")
  end

  test "saving one store keeps what is picked for another", ctx do
    [first, second] = for name <- ["A", "B"], do: deposit_account_fixture(%{name: name <> " Uji"})
    other = in_org(ctx.org, fn -> store_fixture() end)

    select = fn socket, store ->
      [_, options] =
        Regex.run(~r/id="store-account-select-#{store.id}".*?>(.*?)<\/select>/s, html(socket))

      case Regex.run(~r/<option selected[^>]*value="(\d+)"/, options) do
        [_, id] -> String.to_integer(id)
        nil -> nil
      end
    end

    picked =
      event(list(ctx), "pick", %{"store_id" => "#{other.id}", "account_id" => "#{second.id}"})

    params = %{"store_id" => "#{ctx.store.id}", "account_id" => "#{first.id}"}
    saved = picked |> event("pick", params) |> event("assign", params)
    assert select.(saved, ctx.store) == first.id
    assert select.(saved, other) == second.id

    # Once saved, the store shows what is stored, not the pick.
    {:ok, _} = Deposits.Desk.assign_store(ctx.operator, ctx.org.id, ctx.store.id, second.id)
    params = %{"store_id" => "#{other.id}", "account_id" => "#{second.id}"}
    assert saved |> event("assign", params) |> select.(ctx.store) == second.id

    event(saved, "pick", %{"store_id" => %{}, "account_id" => []})
  end

  test "crafted ids change nothing", ctx do
    account = deposit_account_fixture()
    other = organization_fixture()
    {theirs, their_store} = in_org(other, fn -> {deposit_account_fixture(), store_fixture()} end)
    socket = list(ctx)

    for {store_id, account_id} <- [
          {their_store.id, account.id},
          {ctx.store.id, theirs.id},
          {%{}, account.id},
          {ctx.store.id, %{}},
          {"abc", "abc"}
        ] do
      refused = event(socket, "assign", %{"store_id" => store_id, "account_id" => account_id})
      assert flash(refused, :error) == "Toko atau akun tidak ditemukan."
    end

    assert account_of(ctx) == nil

    unknown = edit(ctx, theirs.id)
    assert flash(unknown, :error) == "Akun tidak ditemukan."
    assert live_redirect(unknown) == "/platform/balances/#{ctx.org.id}/deposits"

    nowhere = mount_live(Page, ctx.operator, params: %{"id" => "abc"})
    assert flash(nowhere, :error) == "Usaha tidak ditemukan."
    assert live_redirect(nowhere) == "/platform/balances"
  end
end
