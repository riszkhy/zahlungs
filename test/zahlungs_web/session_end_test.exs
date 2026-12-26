defmodule ZahlungsWeb.SessionEndTest do
  @moduledoc """
  A LiveView checks who is signed in only when it connects, so whatever ends or
  changes a user's access must also close the pages they have open.
  """
  use ZahlungsWeb.ConnCase, async: true

  import Zahlungs.AccountsFixtures
  import Zahlungs.StoresFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Accounts, Organizations}
  alias ZahlungsWeb.{PlatformLive, UserLive}

  @new %{
    "password" => "sandi baru yang panjang",
    "password_confirmation" => "sandi baru yang panjang"
  }

  # Signs `user` in on one more device and listens for its pages being closed.
  defp open_page(user) do
    topic = "users_sessions:#{Base.url_encode64(Accounts.generate_user_session_token(user))}"
    ZahlungsWeb.Endpoint.subscribe(topic)
    topic
  end

  defp admin_fixture do
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    admin
  end

  describe "an admin at /admin/users" do
    setup do
      other = user_fixture()
      bystander = user_fixture()

      %{
        other: other,
        topics: [open_page(other), open_page(other)],
        bystander: open_page(bystander),
        socket: mount_live(UserLive.Index, admin_fixture())
      }
    end

    defp assert_closed(topics) do
      for topic <- topics, do: assert_received(%{event: "disconnect", topic: ^topic})
      refute_received %{event: "disconnect"}
    end

    test "deactivating a user", %{socket: socket, other: other, topics: topics} do
      event(socket, "toggle_active", %{"id" => other.id})
      assert_closed(topics)
    end

    test "resetting their password", %{socket: socket, other: other, topics: topics} do
      socket = event(socket, "prompt_reset", %{"id" => other.id})
      event(socket, "do_reset", %{"user" => %{"password" => "x", "password_confirmation" => "y"}})
      refute_received %{event: "disconnect"}

      event(socket, "do_reset", %{"user" => @new})
      assert_closed(topics)
    end

    test "changing their role", %{socket: socket, other: other, topics: topics} do
      event(socket, "set_role", %{"id" => other.id, "role" => "admin"})
      assert_closed(topics)
    end

    test "moving them to another store", %{socket: socket, other: other, topics: topics} do
      event(socket, "set_store", %{"user_id" => other.id, "store_id" => ""})
      refute_received %{event: "disconnect"}

      event(socket, "set_store", %{"user_id" => other.id, "store_id" => store_fixture().id})
      assert_closed(topics)
    end
  end

  test "changing one's own password closes the other devices' pages", %{conn: conn} do
    user = user_fixture()
    topic = open_page(user)
    conn = log_in_user(conn, user)
    params = %{"action" => "update_password", "user" => @new}

    put(conn, "/users/settings", Map.put(params, "current_password", "salah"))
    refute_received %{event: "disconnect"}

    done =
      put(conn, "/users/settings", Map.put(params, "current_password", valid_user_password()))

    assert_received %{event: "disconnect", topic: ^topic}
    assert done |> get("/users/settings") |> html_response(200)
  end

  test "a password reset through the emailed link closes them", %{conn: conn} do
    user = user_fixture()
    topic = open_page(user)
    token = extract_user_token(&Accounts.deliver_user_reset_password_instructions(user, &1))

    put(conn, "/users/reset_password/#{token}", %{"user" => @new})
    assert_received %{event: "disconnect", topic: ^topic}
  end

  test "suspending an organization closes the pages of its users only" do
    default_org()
    organization = organization_fixture()
    member = in_org(organization, fn -> user_fixture(store_id: store_fixture().id) end)
    topic = open_page(member)
    open_page(user_fixture())

    socket = mount_live(PlatformLive.Organizations, superadmin_fixture())

    event(socket, "set_status", %{"organization_id" => organization.id, "status" => "suspended"})

    assert Organizations.get_organization!(organization.id).status == "suspended"
    assert_received %{event: "disconnect", topic: ^topic}
    refute_received %{event: "disconnect"}
  end
end
