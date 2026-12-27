defmodule ZahlungsWeb.PlatformLive.BalancesTest do
  # Not async: new wallets take gap locks the sandbox holds until the test ends.
  use ZahlungsWeb.ConnCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.CentralServicesFixtures
  import Zahlungs.StoresFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Accounts, Repo, ServiceWallets}
  alias ZahlungsWeb.PlatformLive.Balances

  setup do
    default_org()
    :ok
  end

  defp word, do: "Uji#{System.unique_integer([:positive])}x"

  defp show(org, operator \\ superadmin_fixture()),
    do: mount_live(Balances, operator, action: :show, params: %{"id" => "#{org.id}"})

  defp open(socket, kind), do: event(socket, "open", %{"kind" => kind})

  defp review(socket, amount, attrs \\ %{}) do
    entry = Map.merge(%{"direction" => "add", "amount" => amount, "note" => ""}, attrs)
    event(socket, "review", %{"entry" => entry})
  end

  defp balance?(org, number), do: Decimal.equal?(ServiceWallets.balance(org.id), number)

  # The page's text on one line, without tags.
  defp text(socket) do
    socket |> html() |> String.replace(~r/<[^>]*>/, " ") |> String.replace(~r/\s+/, " ")
  end

  describe "who may open it" do
    test "the platform operator only", %{conn: conn} do
      org = organization_fixture()
      {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
      # Made first: a superadmin's request leaves this process without an organization.
      {cashier, operator} = {user_fixture(), superadmin_fixture()}

      for path <- ["/platform/balances", "/platform/balances/#{org.id}"] do
        assert conn |> get(path) |> redirected_to() == "/users/log_in"

        for user <- [admin, cashier] do
          assert build_conn() |> log_in_user(user) |> get(path) |> redirected_to() == "/"
        end

        html =
          build_conn() |> log_in_user(operator) |> get(path) |> html_response(200)

        assert html =~ "Saldo usaha"
      end
    end
  end

  test "the list shows name, status and balance, and the search narrows it" do
    operator = superadmin_fixture()
    word = word()
    toko = organization_fixture(name: "Toko Contoh #{word}")
    organization_fixture(name: "Kedai Contoh #{word}")
    {:ok, _} = ServiceWallets.top_up(operator, toko.id, %{"amount" => "1250000"})

    socket = Balances |> mount_live(operator) |> event("search", %{"q" => word})

    assert text(socket) =~
             "Kedai Contoh #{word} Aktif Rp 0 Toko Contoh #{word} Aktif Rp 1.250.000"

    socket = event(socket, "search", %{"q" => "toko contoh #{word}"})
    refute html(socket) =~ "Kedai Contoh #{word}"
    assert html(socket) =~ "/platform/balances/#{toko.id}"

    assert socket |> event("search", %{"q" => "tidak ada #{word}"}) |> html() =~
             "Tidak ada usaha dengan nama itu."
  end

  describe "the source of an organization's services" do
    setup do
      clear_central_services()
      %{operator: superadmin_fixture(), org: organization_fixture(name: "Toko Contoh")}
    end

    test "is switched after a confirmation that names the organization", ctx do
      central_account_fixture(ctx.operator)
      socket = show(ctx.org, ctx.operator)
      assert text(socket) =~ "Layanan: akun sendiri"

      popup = event(socket, "ask_source", %{"to" => "central"})
      assert text(popup) =~ "Pakai layanan pusat untuk Toko Contoh?"
      assert text(popup) =~ "setiap layanan memotong saldo usahanya"
      refute text(popup) =~ "Pastikan SBI"
      assert text(popup) =~ "Adminnya perlu mengatur harga jual dulu."
      refute text(popup) =~ "belum tersedia"
      assert Zahlungs.CentralServices.source(ctx.org.id) == "own"

      socket = event(popup, "confirm_source")
      assert flash(socket, :info) == "Toko Contoh sekarang memakai layanan pusat."
      assert text(socket) =~ "Layanan: layanan pusat"
      refute text(socket) =~ "untuk Toko Contoh?"

      socket = socket |> event("ask_source", %{"to" => "own"}) |> event("confirm_source")
      assert Zahlungs.CentralServices.source(ctx.org.id) == "own"
      assert text(socket) =~ "Layanan: akun sendiri"
    end

    test "sells at the default margin at once, where there is one", ctx do
      central_account_fixture(ctx.operator)
      {:ok, _} = Zahlungs.CentralServices.set_default_margin(ctx.operator, "1000")
      popup = ctx.org |> show(ctx.operator) |> event("ask_source", %{"to" => "central"})
      assert text(popup) =~ "Produknya langsung dijual dengan untung bawaan Rp 1.000"
      refute text(popup) =~ "perlu mengatur harga jual dulu"
    end

    test "links to the accounts, and warns before going back, by whether it has any", ctx do
      popup = ctx.org |> show(ctx.operator) |> event("ask_source", %{"to" => "own"})
      refute text(popup) =~ "Akun deposit sendiri"

      assert text(popup) =~
               "Usaha ini tidak punya akun deposit, jadi layanannya berhenti dijual."

      refute text(popup) =~ "lewat akun depositnya sendiri"

      # An account no store uses doesn't keep them selling.
      {account, store} =
        in_org(ctx.org, fn ->
          {Zahlungs.ServicesFixtures.deposit_account_fixture(),
           Zahlungs.StoresFixtures.store_fixture(name: "Cabang Contoh")}
        end)

      popup = ctx.org |> show(ctx.operator) |> event("ask_source", %{"to" => "own"})
      assert text(popup) =~ "Akun deposit sendiri: 1 akun"
      assert html(popup) =~ "/platform/balances/#{ctx.org.id}/deposits"
      assert text(popup) =~ "lewat akun depositnya sendiri"
      assert text(popup) =~ "Layanan berhenti dijual di Cabang Contoh"

      in_org(ctx.org, fn ->
        for store <- [store | Zahlungs.Stores.list_stores()],
            do: Zahlungs.ServicesFixtures.assign_account(store, account)
      end)

      popup = ctx.org |> show(ctx.operator) |> event("ask_source", %{"to" => "own"})
      refute text(popup) =~ "berhenti dijual"
    end

    test "stays without a popup, after Batal, and without an SBI account", ctx do
      socket = show(ctx.org, ctx.operator)
      event(socket, "confirm_source")

      refused = socket |> event("ask_source", %{"to" => "central"}) |> event("confirm_source")
      assert flash(refused, :error) =~ "Isi akun SBI pusat dulu"

      central_account_fixture(ctx.operator)

      socket
      |> event("ask_source", %{"to" => "central"})
      |> event("cancel_source")
      |> event("confirm_source")

      assert Zahlungs.CentralServices.source(ctx.org.id) == "own"
    end
  end

  describe "a top-up" do
    test "is recorded after a confirmation that shows before and after" do
      org = organization_fixture(name: "Toko Contoh")
      operator = superadmin_fixture()

      socket =
        org
        |> show(operator)
        |> open("topup")
        |> review("1.000.000", %{"note" => "transfer Bank Contoh"})

      popup = text(socket)
      assert popup =~ "Tambah saldo Toko Contoh?"
      assert popup =~ "Rp 1.000.000"
      assert popup =~ "Saldo sebelum Rp 0"
      assert popup =~ "Saldo sesudah Rp 1.000.000"
      assert balance?(org, 0)

      socket = event(socket, "confirm")
      assert flash(socket, :info) == "Saldo Toko Contoh ditambah Rp 1.000.000."
      assert balance?(org, 1_000_000)

      page = text(socket)
      refute page =~ "Saldo sebelum"
      assert page =~ "transfer Bank Contoh · oleh #{operator.email}"
      assert page =~ "+Rp 1.000.000"
    end

    test "a second confirm, or one without a popup, records nothing" do
      org = organization_fixture()

      org
      |> show()
      |> event("confirm")
      |> open("topup")
      |> event("confirm")
      |> review("1.000")
      |> event("confirm")
      |> event("confirm")

      assert ServiceWallets.count_entries(org.id) == 1
    end

    test "cancel and back leave the review without recording" do
      org = organization_fixture()
      socket = org |> show() |> open("topup") |> review("1.000", %{"note" => "catatan uji"})

      back = event(socket, "back")
      assert html(back) =~ "catatan uji"
      assert html(back) =~ ~s(value="1.000")
      event(back, "confirm")

      socket |> event("cancel", %{"step" => "review"}) |> event("confirm")
      assert balance?(org, 0)
    end

    test "an amount that isn't whole and positive stays on the form, as typed" do
      org = organization_fixture()

      for {amount, error} <- [
            {"1.500,50", "harus rupiah bulat, tanpa sen"},
            {"-5.000", "isi tanpa tanda minus"},
            {"", "isi jumlahnya"},
            {"0", "harus lebih dari 0"},
            {"1500000.00", "tulis seperti 1.500.000"},
            {"1,500,000", "tulis seperti 1.500.000"},
            {"1.000.000.001", "paling banyak Rp 1.000.000.000"}
          ] do
        socket =
          org |> show() |> open("topup") |> review(amount, %{"note" => "catatan uji"})

        page = html(socket)
        assert page =~ error, "no error for #{inspect(amount)}"
        assert page =~ ~s(value="#{amount}")
        assert page =~ "catatan uji"
        event(socket, "confirm")
      end

      assert ServiceWallets.count_entries(org.id) == 0
    end

    test "an amount with zero cents is read as whole rupiah" do
      socket = organization_fixture() |> show() |> open("topup") |> review("1.500.000,00")
      assert text(socket) =~ "Saldo sesudah Rp 1.500.000 "
    end

    test "the second click of a double click on Lanjut neither confirms nor closes the popup" do
      Application.put_env(:zahlungs, :confirm_pause_ms, 60_000)
      on_exit(fn -> Application.put_env(:zahlungs, :confirm_pause_ms, 0) end)
      org = organization_fixture()

      # The form's dialog is still fading out, and takes the click as one outside it.
      socket =
        org
        |> show()
        |> open("topup")
        |> review("1.000")
        |> event("confirm")
        |> event("cancel", %{"step" => "form"})

      assert balance?(org, 0)
      assert text(socket) =~ "Saldo sesudah Rp 1.000"

      Application.put_env(:zahlungs, :confirm_pause_ms, 0)
      event(socket, "confirm")
      assert balance?(org, 1000)
    end

    test "an organization suspended meanwhile is refused" do
      org = organization_fixture()
      socket = org |> show() |> open("topup") |> review("1.000")
      org |> Ecto.Changeset.change(status: "suspended") |> Repo.update!()

      socket = event(socket, "confirm")

      assert flash(socket, :error) == "Usaha ini tidak aktif, saldonya tidak bisa ditambah."
      assert ServiceWallets.count_entries(org.id) == 0
      refute html(socket) =~ "Tambah saldo"
      assert html(socket) =~ "Koreksi"
    end

    test "can't be opened for a suspended organization" do
      org = organization_fixture(status: "suspended")
      socket = show(org)
      refute html(socket) =~ "Tambah saldo"

      socket = open(socket, "topup")
      assert flash(socket, :error) =~ "tidak aktif"
      refute html(socket) =~ "wallet-form"
    end
  end

  describe "a correction" do
    test "takes away, with a warning when the balance ends below zero" do
      org = organization_fixture(name: "Toko Contoh")

      socket =
        org
        |> show()
        |> open("correction")
        |> review("50.000", %{"direction" => "subtract", "note" => "salah ketik"})

      assert text(socket) =~ "Saldo sesudah -Rp 50.000"
      assert html(socket) =~ "Saldo menjadi minus"

      socket = event(socket, "confirm")
      assert flash(socket, :info) == "Saldo Toko Contoh dikoreksi -Rp 50.000."
      assert balance?(org, -50_000)
    end

    test "adds, without the warning" do
      org = organization_fixture()

      socket =
        org |> show() |> open("correction") |> review("50.000", %{"note" => "kurang catat"})

      refute html(socket) =~ "Saldo menjadi minus"
      event(socket, "confirm")
      assert balance?(org, 50_000)
    end

    test "needs a reason and an amount without a sign" do
      org = organization_fixture()
      socket = org |> show() |> open("correction")

      assert socket |> review("5.000") |> html() =~ "isi alasan koreksi"

      for direction <- ["add", "subtract"] do
        attrs = %{"direction" => direction, "note" => "x"}
        assert socket |> review("-5.000", attrs) |> html() =~ "isi tanpa tanda minus"
      end
    end

    test "the chosen direction stays while the form is filled in" do
      socket =
        organization_fixture()
        |> show()
        |> open("correction")
        |> event("change", %{
          "entry" => %{"direction" => "subtract", "amount" => "7.000", "note" => ""}
        })

      page = html(socket)
      assert page =~ ~r/value="subtract"[^>]*checked|checked[^>]*value="subtract"/
      assert page =~ ~s(value="7.000")
    end
  end

  test "a change made elsewhere shows in the open popup" do
    org = organization_fixture()
    operator = superadmin_fixture()
    socket = org |> show(operator) |> open("topup") |> review("1.000")

    {:ok, _} = ServiceWallets.top_up(operator, org.id, %{"amount" => "20000"})
    socket = info(socket, {:service_wallet_changed, org.id})

    assert text(socket) =~ "Saldo sebelum Rp 20.000"
    assert text(socket) =~ "Saldo sesudah Rp 21.000"
  end

  test "the open page hears of changes" do
    org = organization_fixture()
    operator = superadmin_fixture()

    mount_live(Balances, operator,
      action: :show,
      params: %{"id" => "#{org.id}"},
      connected: true
    )

    {:ok, _} = ServiceWallets.top_up(operator, org.id, %{"amount" => "20000"})
    id = org.id
    assert_received {:service_wallet_changed, ^id}
  end

  test "an unknown organization goes back to the list" do
    for id <- ["999999999", "abc"] do
      socket =
        mount_live(Balances, superadmin_fixture(), action: :show, params: %{"id" => id})

      assert live_redirect(socket) == "/platform/balances"
      assert flash(socket, :error) == "Usaha tidak ditemukan."
    end
  end

  test "entries are paged by 25" do
    org = organization_fixture()
    operator = superadmin_fixture()

    for n <- 1..26 do
      {:ok, _} =
        ServiceWallets.top_up(operator, org.id, %{"amount" => "1000", "note" => "catatan-#{n}."})
    end

    socket = show(org, operator)
    assert html(socket) =~ "catatan-26."
    refute html(socket) =~ "catatan-1."

    for to <- [2, "2", 99] do
      page = socket |> event("page", %{"to" => to}) |> html()
      assert page =~ "catatan-1."
      refute page =~ "catatan-26."
    end

    for to <- [0, "abc", nil],
        do: assert(socket |> event("page", %{"to" => to}) |> html() =~ "catatan-26.")
  end

  describe "low balances" do
    defp central_org(name) do
      import Ecto.Query
      org = organization_fixture(name: name)
      query = where(Zahlungs.Organizations.Organization, id: ^org.id)
      Repo.update_all(query, set: [service_source: "central"])
      org
    end

    test "are tagged, counted, and can be shown alone, also while searching" do
      operator = superadmin_fixture()
      {:ok, before} = ServiceWallets.count_low(operator)
      word = word()
      {low, empty} = {central_org("A #{word}"), central_org("B #{word}")}
      enough = central_org("C #{word}")
      {:ok, _} = ServiceWallets.top_up(operator, low.id, %{"amount" => "5000"})
      {:ok, _} = ServiceWallets.top_up(operator, enough.id, %{"amount" => "100000"})

      ids = fn socket -> Enum.map(socket.assigns.rows, & &1.organization.id) end
      socket = Balances |> mount_live(operator, action: :index) |> event("search", %{"q" => word})
      assert ids.(socket) == [low.id, empty.id, enough.id]
      assert text(socket) =~ "Menipis"
      assert text(socket) =~ "Habis"
      assert text(socket) =~ "Perlu diisi (#{before + 2})"

      # The filter is in the address, so it is still on after topping one up.
      assert socket |> event("toggle_low") |> live_redirect() ==
               "/platform/balances?perlu_diisi=1"

      on = %{"perlu_diisi" => "1"}
      socket = ZahlungsWeb.LiveDriver.patch(socket, :index, on)
      assert ids.(socket) == [empty.id, low.id]
      assert html(socket) =~ "/platform/balances/#{low.id}?perlu_diisi=1"
      page = ZahlungsWeb.LiveDriver.patch(socket, :show, Map.put(on, "id", "#{low.id}"))
      assert html(page) =~ ~s(href="/platform/balances?perlu_diisi=1")
      assert socket |> event("search", %{"q" => "A #{word}"}) |> ids.() == [low.id]
      none = event(socket, "search", %{"q" => "C #{word}"})
      assert text(none) =~ "Tidak ada usaha dengan nama itu yang perlu diisi."
      assert none |> event("toggle_low") |> live_redirect() == "/platform/balances"
      assert none |> ZahlungsWeb.LiveDriver.patch(:index) |> ids.() == [enough.id]
    end

    test "an organization's page shows its tag and limit, not a way to change it" do
      org = central_org("Toko Contoh")
      page = text(show(org))
      assert page =~ "Habis"
      assert page =~ "Diingatkan di bawah Rp 100.000"
      refute page =~ "Ingatkan bila"

      own = text(show(organization_fixture()))
      refute own =~ "Habis"
      refute own =~ "Diingatkan"
    end
  end
end
