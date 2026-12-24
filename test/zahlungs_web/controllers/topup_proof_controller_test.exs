defmodule ZahlungsWeb.TopupProofControllerTest do
  # Not async: the operator's account is one row for the whole platform.
  use ZahlungsWeb.ConnCase, async: false

  import Zahlungs.AccountsFixtures
  import Zahlungs.StoresFixtures
  import Zahlungs.TopupRequestsFixtures

  alias Zahlungs.TopupRequests.Proofs

  setup do
    org = default_org()
    operator = superadmin_fixture()
    topup_account_fixture(operator)
    admin = org_admin_fixture()
    request = topup_request_fixture(admin)
    cashier = user_fixture()

    stranger =
      in_org(organization_fixture(), fn -> org_admin_fixture(store_id: store_fixture().id) end)

    %{
      operator: operator,
      admin: admin,
      cashier: cashier,
      stranger: stranger,
      proof_file: Proofs.path(org.id, request.proof),
      name: request.proof,
      org: org,
      own: "/admin/service-balance/requests/#{request.id}/proof",
      platform: "/platform/balance-requests/#{request.id}/proof"
    }
  end

  defp open(user, path), do: build_conn() |> log_in_user(user) |> get(path)

  test "its admin and the operator get the picture, never kept by a cache", ctx do
    for {user, path} <- [{ctx.admin, ctx.own}, {ctx.operator, ctx.platform}] do
      conn = open(user, path)
      assert conn.status == 200
      assert conn.resp_body == proof()
      assert conn |> get_resp_header("content-type") |> hd() =~ "image/jpeg"
      assert get_resp_header(conn, "cache-control") == ["private, no-store"]
      assert get_resp_header(conn, "x-content-type-options") == ["nosniff"]
    end
  end

  test "nobody else does", ctx do
    assert open(ctx.stranger, ctx.own).status == 404
    assert ctx.cashier |> open(ctx.own) |> redirected_to() == "/"
    assert ctx.admin |> open(ctx.platform) |> redirected_to() == "/"
    assert build_conn() |> get(ctx.own) |> redirected_to() == "/users/log_in"
    assert build_conn() |> get(ctx.platform) |> redirected_to() == "/users/log_in"
    assert get(build_conn(), "/uploads/topup_proofs/#{ctx.org.id}/#{ctx.name}").status == 404
  end

  test "S3 down: a 503 no cache keeps, and still a 404 for anyone else", ctx do
    Zahlungs.StubS3.turn_on()
    Zahlungs.StubS3.fail(:get)
    File.rm!(ctx.proof_file)

    ExUnit.CaptureLog.capture_log(fn ->
      for {user, path} <- [{ctx.admin, ctx.own}, {ctx.operator, ctx.platform}] do
        conn = open(user, path)
        assert response(conn, 503) == "Bukti belum bisa dibuka. Coba lagi."
        assert get_resp_header(conn, "cache-control") == ["private, no-store"]
      end
    end)

    assert open(ctx.stranger, ctx.own).status == 404
  end

  test "an unknown request or a lost file is a 404", ctx do
    for id <- ["abc", "999999999"] do
      assert open(ctx.admin, "/admin/service-balance/requests/#{id}/proof").status == 404
      assert open(ctx.operator, "/platform/balance-requests/#{id}/proof").status == 404
    end

    File.rm!(ctx.proof_file)
    assert open(ctx.operator, ctx.platform).status == 404
  end
end
