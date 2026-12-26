defmodule Zahlungs.HeldCartsOptionsTest do
  @moduledoc "Tunda with options and notes."
  use Zahlungs.DataCase, async: true

  import Zahlungs.CatalogFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{Accounts, HeldCarts, MenuOptions}

  setup do
    store = coffee_store_fixture()
    cashier = user_on_shift_fixture(%{store_id: store.id})
    {:ok, admin} = Accounts.set_user_role(Zahlungs.AccountsFixtures.user_fixture(), "admin")
    kopi = menu_fixture(%{name: "Es Kopi Susu", price: Decimal.new(18_000)})
    size = option_group_fixture(name: "Ukuran", products: [kopi])

    extra =
      option_group_fixture(
        name: "Tambahan",
        kind: "many",
        options: [{"Extra shot", 6000, 2500}],
        products: [kopi]
      )

    %{cashier: cashier, admin: admin, kopi: kopi, size: size, extra: extra}
  end

  # A cart line as the cashier screen holds it: Besar with Extra shot.
  defp line(ctx, attrs \\ %{}) do
    options =
      for {group, name} <- [{ctx.size, "Besar"}, {ctx.extra, "Extra shot"}],
          do: %{id: option_id(group, name), group: group.name, name: name}

    Map.merge(
      %{product_id: ctx.kopi.id, quantity: 2, options: options, note: "es sedikit"},
      attrs
    )
  end

  defp hold!(ctx, items) do
    {:ok, held} = HeldCarts.hold(ctx.cashier, items, %{})
    held
  end

  defp resume!(ctx, held) do
    {:ok, resumed} = HeldCarts.resume(ctx.cashier, held.id)
    resumed
  end

  test "options and the note come back, at today's prices", ctx do
    held = hold!(ctx, [line(ctx), line(ctx, %{options: [], note: nil, quantity: 1})])

    {:ok, _} =
      MenuOptions.save_group(ctx.admin, ctx.size, %{
        options: [
          %{id: option_id(ctx.size, "Reguler"), name: "Reguler"},
          %{id: option_id(ctx.size, "Besar"), name: "Besar", price: 7000}
        ]
      })

    assert %{items: [first, second], adjusted: 0} = resume!(ctx, held)
    assert %{quantity: 2, note: "es sedikit", missing: [], dropped: []} = first
    assert MenuOptions.label(first.options) == "Besar, Extra shot"
    assert Decimal.equal?(MenuOptions.extra(first.options, :price), 13_000)

    # An incomplete line can be held; it still asks for its size.
    assert %{quantity: 1, options: [], note: nil, missing: ["Ukuran"], dropped: []} = second
  end

  test "a sold-out or deleted option is dropped by name, and its group asks again", ctx do
    held = hold!(ctx, [line(ctx)])
    :ok = MenuOptions.set_available(ctx.admin, option_id(ctx.size, "Besar"), false)
    :ok = MenuOptions.delete_group(ctx.admin, ctx.extra.id)

    assert %{items: [item]} = resume!(ctx, held)

    assert %{options: [], missing: ["Ukuran"], dropped: ["Besar", "Extra shot"], quantity: 2} =
             item
  end

  test "a group that no longer applies asks nothing", ctx do
    held = hold!(ctx, [line(ctx)])
    :ok = MenuOptions.delete_group(ctx.admin, ctx.size.id)

    assert %{items: [%{missing: [], dropped: ["Besar"], options: [%{name: "Extra shot"}]}]} =
             resume!(ctx, held)
  end

  test "an option deleted before holding is known by its name", ctx do
    line = line(ctx)
    :ok = MenuOptions.delete_group(ctx.admin, ctx.extra.id)
    held = hold!(ctx, [line])

    assert %{items: [%{dropped: ["Extra shot"], options: [%{name: "Besar"}]}]} =
             resume!(ctx, held)
  end

  test "the list's total counts the options that can be had", ctx do
    hold!(ctx, [line(ctx)])
    assert [%{units: 2, total: total}] = HeldCarts.list(ctx.cashier)
    assert Decimal.equal?(total, 2 * 29_000)

    :ok = MenuOptions.set_available(ctx.admin, option_id(ctx.extra, "Extra shot"), false)
    assert [%{total: total}] = HeldCarts.list(ctx.cashier)
    assert Decimal.equal?(total, 2 * 23_000)
  end
end
