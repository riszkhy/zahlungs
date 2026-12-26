defmodule ZahlungsWeb.StoreScreenLiveTest do
  @moduledoc "The admin's page of a store's screen link (`/admin/stores/:id/screen`)."
  use ZahlungsWeb.ConnCase, async: true

  import Zahlungs.AccountsFixtures
  import Zahlungs.StoresFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Accounts, QueueScreen}
  alias ZahlungsWeb.StoreLive
  alias ZahlungsWeb.TableQr

  setup do
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    %{admin: admin, store: coffee_store_fixture(%{name: "Kedai Contoh"})}
  end

  defp open(ctx, store \\ nil),
    do: mount_live(StoreLive.Screen, ctx.admin, params: %{"id" => "#{(store || ctx.store).id}"})

  defp token(ctx), do: Zahlungs.Repo.reload!(ctx.store).screen_token

  test "is for an admin of the store's organization", ctx do
    path = "/admin/stores/#{ctx.store.id}/screen"
    assert ctx.conn |> log_in_user(user_fixture()) |> get(path) |> redirected_to() == "/"
    assert ctx.conn |> get(path) |> redirected_to() =~ "/users/log_in"
    assert ctx.conn |> log_in_user(ctx.admin) |> get(path) |> html_response(200) =~ "Buat link"

    elsewhere = in_org(organization_fixture(), fn -> coffee_store_fixture() end)
    assert_raise Ecto.NoResultsError, fn -> open(ctx, elsewhere) end
  end

  test "a retail store has none", ctx do
    retail = store_fixture()
    socket = open(ctx, retail)
    assert html(socket) =~ "hanya untuk cabang Kedai kopi"
    refute html(socket) =~ "Buat link"

    html(event(socket, "create"))
    assert Zahlungs.Repo.reload!(retail).screen_token == nil
  end

  test "makes the link, and shows it with its QR code", ctx do
    socket = open(ctx)
    assert html(socket) =~ "Buat link"
    assert html(socket) =~ "Selesai"
    refute html(socket) =~ "QR layar panggilan"

    socket = event(socket, "create")
    address = TableQr.link("/q/" <> token(ctx))
    html = html(socket)
    assert html =~ address
    assert html =~ ~s(data-copy="#{address}")
    assert html =~ ~s(aria-label="Salin link #{address}")
    assert html =~ TableQr.qr(address)
    refute html =~ "Buat link"

    assert [link] = Regex.run(~r{<a[^>]*href="#{Regex.escape(address)}"[^>]*>}, html)
    assert link =~ ~s(target="_blank")
    assert link =~ ~s(rel="noopener")

    # A second press, or another tab that still shows the button.
    before = token(ctx)
    event(socket, "create")
    assert token(ctx) == before
  end

  test "two tabs pressing Buat link agree on one link", ctx do
    [first, second] = [open(ctx), open(ctx)]
    event(first, "create")
    made = token(ctx)
    assert html(event(second, "create")) =~ made
    assert token(ctx) == made
  end

  test "replacing it asks first", ctx do
    {:ok, store} = QueueScreen.new_link(ctx.admin, ctx.store.id)
    old = store.screen_token

    # Without the popup nothing happens.
    socket = event(open(ctx), "confirm_replace")
    assert token(ctx) == old

    socket = event(socket, "ask_replace")
    assert html(socket) =~ "Layar dan HP yang memakai link lama langsung berhenti."
    socket = event(socket, "cancel_replace")
    refute html(socket) =~ "Layar dan HP yang memakai link lama"
    event(socket, "confirm_replace")
    assert token(ctx) == old

    socket = socket |> event("ask_replace") |> event("confirm_replace")
    new = token(ctx)
    assert new != old
    assert html(socket) =~ new
    refute html(socket) =~ old
    refute html(socket) =~ "Layar dan HP yang memakai link lama"

    event(socket, "confirm_replace")
    assert token(ctx) == new
  end

  test "someone who is no longer an admin is refused", ctx do
    socket = open(ctx)
    {:ok, _} = Accounts.set_user_role(ctx.admin, "cashier")
    socket = event(socket, "create")
    assert flash(socket, :error) == "Hanya admin yang bisa mengatur layar panggilan."
    assert token(ctx) == nil
  end

  test "Toko leads there, for a coffee store only", ctx do
    retail = store_fixture()
    html = html(mount_live(StoreLive.Index, ctx.admin, action: :index))
    assert html =~ ~r{href="/admin/stores/#{ctx.store.id}/screen"[^>]*>\s*Layar panggilan}
    refute html =~ "/admin/stores/#{retail.id}/screen"
  end
end
