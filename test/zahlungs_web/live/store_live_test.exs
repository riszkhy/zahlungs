defmodule ZahlungsWeb.StoreLiveTest do
  @moduledoc """
  Store management (`/admin/stores`) and the login history (`/admin/logins`):
  access via `get/2`, behaviour by driving the LiveViews' callbacks.
  """
  use ZahlungsWeb.ConnCase, async: true

  import Zahlungs.AccountsFixtures
  import Zahlungs.StoresFixtures
  import Zahlungs.ServicesFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Accounts, Stores}
  alias ZahlungsWeb.{LoginLive, StoreLive}

  defp admin_fixture do
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    admin
  end

  describe "the business type" do
    import Zahlungs.ShiftsFixtures

    test "the store form has the type, following the organization by default" do
      store = store_fixture()

      html =
        StoreLive.Index
        |> mount_live(admin_fixture(), action: :edit, params: %{"id" => "#{store.id}"})
        |> html()

      [select] = Regex.run(~r/<select[^>]*name="store\[business_type\]".*?<\/select>/s, html)
      assert select =~ ~r/<option[^>]*value=""[^>]*>Ikut organisasi \(Toko\)<\/option>/
      assert select =~ ~r/<option[^>]*value="retail"[^>]*>Toko<\/option>/
      assert select =~ ~r/<option[^>]*value="coffee"[^>]*>Kedai kopi<\/option>/
    end

    test "the branch wizard has it too" do
      html = StoreLive.Register |> mount_live(admin_fixture(), action: :new) |> html()
      assert html =~ ~s(name="store[business_type]")
    end

    test "saving a store's type, and each row shows its effective type" do
      store = store_fixture(name: "Cabang Kopi")
      admin = admin_fixture()

      socket =
        StoreLive.Index
        |> mount_live(admin, action: :edit, params: %{"id" => "#{store.id}"})
        |> event("save", %{
          "store" => %{"name" => "Cabang Kopi", "code" => store.code, "business_type" => "coffee"}
        })

      assert Stores.business_type(Stores.get_store!(store.id)) == "coffee"
      assert socket |> html() |> String.contains?("Kedai kopi")
    end

    test "the organization's default type is set from the page" do
      admin = admin_fixture()
      socket = StoreLive.Index |> mount_live(admin)
      html = html(socket)

      assert html =~ "Jenis usaha bawaan"
      assert html =~ ~s(name="business_type")

      socket = event(socket, "save_business_type", %{"business_type" => "coffee"})
      assert Zahlungs.Organizations.business_type(admin.organization_id) == "coffee"
      assert flash(socket, :info)
    end

    test "the default type can't change while a following store has an open shift" do
      admin = admin_fixture()
      user_on_shift_fixture()

      socket =
        StoreLive.Index
        |> mount_live(admin)
        |> event("save_business_type", %{"business_type" => "coffee"})

      assert flash(socket, :error) ==
               "Tidak bisa diubah selama ada shift yang masih buka di cabang ini."

      assert Zahlungs.Organizations.business_type(admin.organization_id) == "retail"
    end
  end

  describe "/admin/stores access control" do
    test "redirects guests to the log in page", %{conn: conn} do
      assert redirected_to(get(conn, "/admin/stores")) == "/users/log_in"
    end

    test "redirects cashiers to /", %{conn: conn} do
      assert conn |> log_in_user(user_fixture()) |> get("/admin/stores") |> redirected_to() == "/"
    end

    test "lists the stores for admins, with a link in the navbar", %{conn: conn} do
      store = store_fixture(name: "Cabang Daftar", address: "Jl. Mawar 1")

      response =
        conn |> log_in_user(admin_fixture()) |> get("/admin/stores") |> html_response(200)

      assert response =~ "Cabang Daftar"
      assert response =~ store.code
      assert response =~ "Jl. Mawar 1"
      assert response =~ ~s(href="/admin/stores")
    end

    test "stores are created through the registration wizard only", %{conn: conn} do
      conn = log_in_user(conn, admin_fixture())

      assert conn |> get("/admin/stores/new") |> response(404)

      response = conn |> get("/admin/stores") |> html_response(200)
      assert response =~ "Daftar cabang"
      refute response =~ "Toko baru"
    end
  end

  describe "managing stores" do
    setup do
      %{admin: admin_fixture()}
    end

    test "an invalid edit keeps the modal open with the errors", %{admin: admin} do
      store = store_fixture()

      socket =
        StoreLive.Index
        |> mount_live(admin, action: :edit, params: %{"id" => "#{store.id}"})
        |> event("save", %{"store" => %{"name" => "", "code" => store.code}})

      assert socket.assigns.form.errors[:name]
      assert live_redirect(socket) == nil
      assert Stores.get_store!(store.id).name == store.name
    end

    test "edits a store", %{admin: admin} do
      store = store_fixture()

      socket =
        StoreLive.Index
        |> mount_live(admin, action: :edit, params: %{"id" => "#{store.id}"})
        |> event("save", %{"store" => %{"name" => "Nama Baru", "code" => store.code}})

      assert flash(socket, :info) == "Toko disimpan."
      assert Stores.get_store!(store.id).name == "Nama Baru"
    end

    test "the deposit account is not the admin's to pick", %{admin: admin} do
      store = store_fixture()
      [own, other] = [deposit_account_fixture(), deposit_account_fixture()]
      assign_account(store, own)

      socket = mount_live(StoreLive.Index, admin, action: :edit, params: %{"id" => "#{store.id}"})
      refute html(socket) =~ "Akun deposit"
      refute html(socket) =~ own.name

      # A crafted field is ignored, and the rest of the save keeps the account.
      params = %{"name" => "Nama Baru", "code" => store.code, "deposit_account_id" => other.id}
      socket = event(socket, "save", %{"store" => params})

      assert flash(socket, :info) == "Toko disimpan."

      assert %{name: "Nama Baru", deposit_account_id: account_id} = Stores.get_store!(store.id)
      assert account_id == own.id

      refute StoreLive.Register |> mount_live(admin) |> html() =~ "Akun deposit"
    end

    test "deactivates and reactivates a store", %{admin: admin} do
      store = store_fixture()
      socket = mount_live(StoreLive.Index, admin)

      socket = event(socket, "toggle_active", %{"id" => store.id})
      refute Stores.get_store!(store.id).active
      assert flash(socket, :info) =~ "dinonaktifkan"

      event(socket, "toggle_active", %{"id" => "#{store.id}"})
      assert Stores.get_store!(store.id).active
    end

    test "the store the admin is working in cannot be deactivated", %{admin: admin} do
      socket =
        StoreLive.Index |> mount_live(admin) |> event("toggle_active", %{"id" => admin.store_id})

      assert flash(socket, :error) =~ "sedang Anda pakai"
      assert Stores.get_store!(admin.store_id).active
    end
  end

  describe "/admin/logins" do
    test "is for admins only", %{conn: conn} do
      assert redirected_to(get(conn, "/admin/logins")) == "/users/log_in"
      assert conn |> log_in_user(user_fixture()) |> get("/admin/logins") |> redirected_to() == "/"
    end

    test "lists logins with who, where and how far from the store", %{conn: conn} do
      store = store_fixture(name: "Cabang Log", latitude: -6.175392, longitude: 106.827153)
      cashier = user_fixture(store_id: store.id)

      {:ok, _} =
        Accounts.record_login(cashier, %{"latitude" => "-6.194957", "longitude" => "106.823081"})

      {:ok, _} = Accounts.record_login(cashier)

      response =
        conn |> log_in_user(admin_fixture()) |> get("/admin/logins") |> html_response(200)

      assert response =~ "Riwayat login"
      assert response =~ cashier.email
      assert response =~ "Cabang Log"
      assert response =~ "2,2 km"
      assert response =~ "https://www.google.com/maps?q=-6.194957,106.823081"
      assert response =~ "tanpa lokasi"
    end

    test "filters by store and by user" do
      other_store = store_fixture()
      cashier = user_fixture()
      elsewhere = user_fixture(store_id: other_store.id)
      {:ok, mine} = Accounts.record_login(cashier)
      {:ok, theirs} = Accounts.record_login(elsewhere)

      socket = mount_live(LoginLive.Index, admin_fixture())

      by_store = event(socket, "filter", %{"store_id" => "#{other_store.id}", "user_id" => ""})
      assert Enum.map(by_store.assigns.logins, & &1.id) == [theirs.id]

      by_user = event(socket, "filter", %{"store_id" => "", "user_id" => "#{cashier.id}"})
      assert Enum.map(by_user.assigns.logins, & &1.id) == [mine.id]

      both =
        event(socket, "filter", %{"store_id" => "#{other_store.id}", "user_id" => "#{cashier.id}"})

      assert both.assigns.logins == []
    end
  end
end
