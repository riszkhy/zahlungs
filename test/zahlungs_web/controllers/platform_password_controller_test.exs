defmodule ZahlungsWeb.PlatformPasswordControllerTest do
  use ZahlungsWeb.ConnCase, async: true

  import Zahlungs.AccountsFixtures

  alias Zahlungs.Accounts

  @path "/platform/profile/password"
  @new "sandi baru yang panjang"

  setup %{conn: conn} do
    operator = superadmin_fixture()
    %{operator: operator, conn: log_in_user(conn, operator)}
  end

  defp change(conn, attrs \\ %{}) do
    put(
      conn,
      @path,
      Map.merge(
        %{
          "current_password" => valid_user_password(),
          "password" => @new,
          "password_confirmation" => @new
        },
        attrs
      )
    )
  end

  defp password?(user, password),
    do: Accounts.get_user_by_email_and_password(user.email, password) != nil

  test "changes it, keeps this session and ends the others", %{conn: conn, operator: operator} do
    other = log_in_user(build_conn(), operator)
    done = change(conn)

    assert redirected_to(done) == "/platform/profile"
    assert Phoenix.Flash.get(done.assigns.flash, :info) =~ "Password diganti."
    assert password?(operator, @new)
    refute password?(operator, valid_user_password())

    assert get_session(done, :user_token) != get_session(conn, :user_token)
    assert done |> get("/platform/profile") |> html_response(200)
    assert other |> get("/platform/profile") |> redirected_to() == "/users/log_in"
  end

  test "closes the pages other devices have open", %{conn: conn, operator: operator} do
    other = log_in_user(build_conn(), operator)
    stranger = log_in_user(build_conn(), superadmin_fixture())
    for open <- [conn, other, stranger], do: ZahlungsWeb.Endpoint.subscribe(live_socket(open))

    change(conn, %{"current_password" => "salah"})
    refute_received %{event: "disconnect"}

    done = change(conn)

    for open <- [conn, other] do
      topic = live_socket(open)
      assert_received %{event: "disconnect", topic: ^topic}
    end

    refute_received %{event: "disconnect"}
    assert get_session(done, :live_socket_id) == live_socket(done)
  end

  test "closes them too on a device that was remembered", %{conn: conn, operator: operator} do
    signed_in =
      build_conn()
      |> post("/users/log_in", %{
        "user" => %{
          "email" => operator.email,
          "password" => valid_user_password(),
          "remember_me" => "true"
        }
      })

    # The browser was closed since: only the cookie is left.
    cookie = "_zahlungs_web_user_remember_me"

    remembered =
      build_conn()
      |> put_req_cookie(cookie, signed_in.resp_cookies[cookie].value)
      |> get("/platform/profile")

    assert html_response(remembered, 200)
    topic = get_session(remembered, :live_socket_id)
    assert is_binary(topic)
    ZahlungsWeb.Endpoint.subscribe(topic)
    change(conn)
    assert_received %{event: "disconnect", topic: ^topic}
  end

  defp live_socket(conn),
    do: "users_sessions:#{conn |> get_session(:user_token) |> Base.url_encode64()}"

  test "says what is wrong and changes nothing", %{conn: conn, operator: operator} do
    for {attrs, message} <- [
          {%{"current_password" => "salah"}, "Password lama salah."},
          {%{"password_confirmation" => "lain"}, "Ulangan password baru tidak sama."},
          {%{"password" => "pendek", "password_confirmation" => "pendek"},
           "Password baru 12 sampai 72 karakter."},
          {%{"password" => "", "password_confirmation" => ""},
           "Password baru 12 sampai 72 karakter."},
          {%{"password_confirmation" => nil}, "Ulangan password baru tidak sama."},
          {%{"password" => %{"a" => "b"}}, "Password baru 12 sampai 72 karakter."},
          {%{"current_password" => ["a"]}, "Password lama salah."}
        ] do
      refused = change(conn, attrs)
      assert redirected_to(refused) == "/platform/profile"
      assert Phoenix.Flash.get(refused.assigns.flash, :error) =~ message
      assert get_session(refused, :user_token) == get_session(conn, :user_token)
    end

    refused = put(conn, @path, %{})
    assert Phoenix.Flash.get(refused.assigns.flash, :error) =~ "Password lama salah."
    assert password?(operator, valid_user_password())
  end

  test "is for the platform operator only" do
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")

    for user <- [user_fixture(), admin] do
      assert build_conn() |> log_in_user(user) |> change() |> redirected_to() == "/"
      assert password?(user, valid_user_password())
    end

    assert build_conn() |> change() |> redirected_to() == "/users/log_in"
  end

  test "the page posts its form here", %{conn: conn} do
    page = conn |> get("/platform/profile") |> html_response(200)
    [form] = Regex.run(~r/<form[^>]*action="#{@path}".*?<\/form>/s, page)

    for name <- ~w(current_password password password_confirmation),
        do: assert(form =~ ~s(name="#{name}"))

    assert form =~ ~r/name="_method"[^>]*value="put"/
    assert form =~ ~s(name="_csrf_token")
    # The browser would cut a longer one that is pasted, without a word.
    refute form =~ "maxlength"
    # Else a balance that changes meanwhile would empty what is typed.
    assert form |> String.split(~s(phx-update="ignore")) |> length() == 4
  end
end
