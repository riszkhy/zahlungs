defmodule Zahlungs.MenuOptionsTest do
  use Zahlungs.DataCase, async: true

  import Zahlungs.AccountsFixtures
  import Zahlungs.CatalogFixtures
  import Zahlungs.StoresFixtures

  alias Zahlungs.{Accounts, Catalog, MenuOptions, Repo}
  alias Zahlungs.MenuOptions.{Group, Option}

  defp admin_fixture do
    {:ok, admin} = Accounts.set_user_role(user_fixture(), "admin")
    admin
  end

  defp save(attrs, group \\ %Group{}) do
    MenuOptions.save_group(
      admin_fixture(),
      group,
      Map.merge(%{name: "Ukuran", kind: "one", options: [%{name: "Reguler"}]}, Map.new(attrs))
    )
  end

  defp sold_out(group, id) do
    options = Enum.map(group.options, &if(&1.id == id, do: %{&1 | available: false}, else: &1))
    %{group | options: options}
  end

  defp options_of(changeset), do: errors_on(changeset)[:options]

  describe "save_group/3" do
    test "saves a group with its options in order, attached to its menu items" do
      kopi = menu_fixture(%{name: "Es Kopi Susu"})
      teh = menu_fixture(%{name: "Teh Tarik"})

      assert {:ok, group} =
               save(
                 name: "  Ukuran ",
                 product_ids: [kopi.id, teh.id],
                 options: [
                   %{name: "Reguler", price: "", cost: "", preselected: true},
                   %{name: "Besar", price: "5000", cost: "2000"},
                   %{name: "Jumbo", price: 9000, available: false}
                 ]
               )

      assert group.name == "Ukuran"

      assert [
               %{name: "Reguler", preselected: true, available: true},
               %{name: "Besar", preselected: false},
               %{name: "Jumbo", available: false}
             ] = group.options

      assert Enum.map(group.options, &Decimal.to_integer(&1.price)) == [0, 5000, 9000]
      assert Enum.map(group.options, &Decimal.to_integer(&1.cost)) == [0, 2000, 0]

      assert [%{menu_count: 2, name: "Ukuran", options: [_, _, _]}] = MenuOptions.list_groups()
      assert Enum.sort(MenuOptions.get_group!(group.id).product_ids) == [kopi.id, teh.id]
      assert %{} = by_product = MenuOptions.groups_for([kopi.id, teh.id])
      assert [%{name: "Ukuran"}] = by_product[kopi.id]
    end

    test "groups keep the order they were made in, and can be moved" do
      for name <- ~w(Ukuran Gula Tambahan), do: {:ok, _} = save(name: name)
      names = fn -> Enum.map(MenuOptions.list_groups(), & &1.name) end
      assert names.() == ~w(Ukuran Gula Tambahan)

      [_, gula, tambahan] = MenuOptions.list_groups()
      admin = admin_fixture()
      assert MenuOptions.move_group(admin, tambahan.id, :up) == :ok
      assert names.() == ~w(Ukuran Tambahan Gula)
      # Already last: nothing happens.
      assert MenuOptions.move_group(admin, gula.id, :down) == :ok
      assert names.() == ~w(Ukuran Tambahan Gula)
    end

    test "what a group must be" do
      assert {:error, changeset} = save(name: " ", kind: "lain", options: [])
      assert %{name: [_], kind: [_], options: ["isi minimal satu pilihan"]} = errors_on(changeset)

      assert {:error, changeset} = save(name: String.duplicate("a", 41))
      assert %{name: [_]} = errors_on(changeset)

      many = for n <- 1..21, do: %{name: "Pilihan #{n}"}
      assert {:error, changeset} = save(options: many)
      assert options_of(changeset) == ["paling banyak 20 pilihan"]
      assert {:ok, _} = save(name: "Dua puluh", options: Enum.take(many, 20))

      {:ok, _} = save(name: "Gula")
      assert {:error, changeset} = save(name: "gula")
      assert %{name: ["sudah ada"]} = errors_on(changeset)
    end

    test "what an option must be" do
      for {option, field} <- [
            {%{name: ""}, :name},
            {%{name: String.duplicate("a", 41)}, :name},
            {%{name: "Besar", price: -1}, :price},
            {%{name: "Besar", price: "1500.5"}, :price},
            {%{name: "Besar", price: 10_000_001}, :price},
            {%{name: "Besar", cost: -1}, :cost},
            {%{name: "Besar", cost: 10_000_001}, :cost},
            {%{name: "Besar", price: 5000, preselected: true}, :preselected}
          ] do
        assert {:error, changeset} = save(options: [option])
        assert [%{^field => [_]}] = options_of(changeset), inspect(option)
      end

      assert {:ok, _} = save(options: [%{name: "Besar", price: 10_000_000, cost: 10_000_000}])
    end

    test "names in a group differ, and only one is preselected" do
      assert {:error, changeset} = save(options: [%{name: "Besar"}, %{name: "besar "}])
      assert options_of(changeset) == [%{}, %{name: ["sudah ada di grup ini"]}]

      two = [%{name: "Normal", preselected: true}, %{name: "Sedikit", preselected: true}]
      assert {:error, changeset} = save(options: two)
      assert options_of(changeset) == [%{}, %{preselected: ["hanya satu pilihan bawaan"]}]

      # "Boleh beberapa" has none.
      assert {:ok, %{options: [%{preselected: false}, %{preselected: false}]}} =
               save(kind: "many", options: two)
    end

    test "saving again keeps, changes, swaps, adds and removes options" do
      {:ok, group} = save(options: [%{name: "A"}, %{name: "B"}, %{name: "C"}])
      [a, b, c] = group.options

      assert {:ok, saved} =
               save(
                 [
                   name: "Rasa",
                   options: [
                     %{id: b.id, name: "A"},
                     %{id: a.id, name: "B", price: 1000},
                     %{name: "D"}
                   ]
                 ],
                 group
               )

      assert saved.id == group.id and saved.name == "Rasa"
      assert [%{name: "A"} = first, %{name: "B"} = second, %{name: "D"} = third] = saved.options
      assert first.id == b.id and second.id == a.id
      assert third.id not in [a.id, b.id, c.id]
      refute Repo.get(Option, c.id)
      assert Enum.map(MenuOptions.get_group!(group.id).options, & &1.name) == ~w(A B D)
    end

    test "a stale screen writes over what is in the database, never a mix" do
      {:ok, group} = save(options: [%{name: "A"}, %{name: "B"}])
      [a, _b] = group.options
      {:ok, _} = save([options: [%{id: a.id, name: "A"}, %{name: "X"}]], group)
      {:ok, saved} = save([options: [%{id: a.id, name: "A"}, %{name: "Y"}]], group)

      assert Enum.map(saved.options, & &1.name) == ~w(A Y)
      assert Enum.map(MenuOptions.get_group!(group.id).options, & &1.name) == ~w(A Y)
    end

    test "a group deleted meanwhile is not found" do
      {:ok, group} = save([])
      :ok = MenuOptions.delete_group(admin_fixture(), group.id)
      assert save([name: "Lagi"], group) == {:error, :not_found}
    end
  end

  describe "menu items" do
    test "goods can't have options, and a menu item turned goods loses them" do
      kopi = menu_fixture()
      group = option_group_fixture(products: [kopi, product_fixture()])
      assert MenuOptions.get_group!(group.id).product_ids == [kopi.id]

      {:ok, _} = Catalog.update_product(store_scope(), kopi, %{kind: "goods"})
      assert MenuOptions.get_group!(group.id).product_ids == []
      assert MenuOptions.groups_for([kopi.id]) == %{}
    end

    test "the product form's choice of groups" do
      [a, b] = for _ <- 1..2, do: option_group_fixture()

      {:ok, kopi} =
        Catalog.create_product(
          store_scope(),
          %{name: "Kopi", price: 10_000, kind: "menu"},
          option_group_ids: [b.id, a.id]
        )

      ids = fn -> Enum.map(MenuOptions.groups_for([kopi.id])[kopi.id] || [], & &1.id) end
      assert ids.() == [a.id, b.id]

      # Not said: left as they are.
      {:ok, _} = Catalog.update_product(store_scope(), kopi, %{name: "Kopi Hitam"})
      assert ids.() == [a.id, b.id]

      {:ok, _} = Catalog.update_product(store_scope(), kopi, %{}, option_group_ids: [b.id])
      assert ids.() == [b.id]
      {:ok, _} = Catalog.update_product(store_scope(), kopi, %{}, option_group_ids: [])
      assert ids.() == []
    end

    test "at most 10 groups a menu item, from either side" do
      kopi = menu_fixture(%{name: "Kopi Penuh"})
      groups = for _ <- 1..11, do: option_group_fixture()
      ids = Enum.map(groups, & &1.id)

      assert {:error, changeset} =
               Catalog.update_product(store_scope(), kopi, %{name: "Lain"}, option_group_ids: ids)

      assert %{option_group_ids: ["paling banyak 10 grup"]} = errors_on(changeset)
      assert Catalog.get_product!(store_scope(), kopi.id).name == "Kopi Penuh"

      {:ok, _} =
        Catalog.update_product(store_scope(), kopi, %{}, option_group_ids: Enum.take(ids, 10))

      assert {:error, changeset} = save(name: "Kesebelas", product_ids: [kopi.id])
      assert %{product_ids: ["Kopi Penuh sudah punya 10 grup"]} = errors_on(changeset)
      refute Repo.get_by(Group, name: "Kesebelas")

      # Saving one it already has is fine.
      first = MenuOptions.get_group!(hd(ids))
      assert {:ok, _} = save([name: "Pertama", product_ids: [kopi.id]], first)
    end
  end

  describe "who may change groups" do
    test "only an admin, by the role in the database" do
      group = option_group_fixture()
      [option | _] = group.options
      cashier = user_fixture()

      for user <- [cashier, %{cashier | role: "admin"}] do
        assert MenuOptions.save_group(user, group, %{name: "X"}) == {:error, :not_admin}
        assert MenuOptions.delete_group(user, group.id) == {:error, :not_admin}
        assert MenuOptions.set_available(user, option.id, false) == {:error, :not_admin}
        assert MenuOptions.move_group(user, group.id, :up) == {:error, :not_admin}
      end

      assert MenuOptions.set_available(admin_fixture(), option.id, false) == :ok
      assert [%{available: false}, %{available: true}] = MenuOptions.get_group!(group.id).options
    end

    test "another organization's group, option or menu item can't be reached" do
      default_store()
      admin = admin_fixture()

      {theirs, their_menu} =
        in_org(organization_fixture(), fn ->
          store = store_fixture()
          {:ok, other} = Accounts.set_user_role(user_fixture(store_id: store.id), "admin")

          {:ok, menu} =
            Catalog.create_product(Zahlungs.Scope.for_store(store), %{
              name: "Kopi",
              price: 1,
              kind: "menu"
            })

          {:ok, group} =
            MenuOptions.save_group(other, %Group{}, %{
              name: "Ukuran",
              kind: "one",
              options: [%{name: "Reguler"}],
              product_ids: [menu.id]
            })

          {group, menu}
        end)

      Repo.put_org_id(admin.organization_id)
      assert MenuOptions.list_groups() == []
      refute MenuOptions.any_groups?()
      assert MenuOptions.groups_for([their_menu.id]) == %{}
      assert_raise Ecto.NoResultsError, fn -> MenuOptions.get_group!(theirs.id) end
      assert MenuOptions.save_group(admin, theirs, %{name: "X"}) == {:error, :not_found}
      assert MenuOptions.delete_group(admin, theirs.id) == {:error, :not_found}
      assert MenuOptions.move_group(admin, theirs.id, :up) == {:error, :not_found}

      assert MenuOptions.set_available(admin, hd(theirs.options).id, false) ==
               {:error, :not_found}

      # Its menu item isn't attached to ours, nor its group to ours.
      {:ok, ours} = save(product_ids: [their_menu.id])
      assert MenuOptions.get_group!(ours.id).product_ids == []

      {:ok, kopi} =
        Catalog.create_product(store_scope(), %{name: "K", price: 1, kind: "menu"},
          option_group_ids: [theirs.id]
        )

      assert MenuOptions.groups_for([kopi.id]) == %{}
    end
  end

  test "the rule" do
    size =
      option_group_fixture(name: "Ukuran", options: [{"Reguler", 0, 0}, {"Besar", 5000, 2000}])

    extra =
      option_group_fixture(
        name: "Tambahan",
        kind: "many",
        options: [{"Extra shot", 6000, 2500}, {"Oat milk", 8000, 5000}]
      )

    groups = [size, extra]
    [regular, large] = Enum.map(size.options, & &1.id)
    [shot, oat] = Enum.map(extra.options, & &1.id)

    fit = MenuOptions.fit(groups, [oat, large, shot])
    assert MenuOptions.label(fit.options) == "Besar, Extra shot, Oat milk"
    assert [%{id: ^large, group: "Ukuran", name: "Besar"} | _] = fit.options
    assert Decimal.equal?(MenuOptions.extra(fit.options, :price), 19_000)
    assert Decimal.equal?(MenuOptions.extra(fit.options, :cost), 9500)
    assert %{missing: [], dropped?: false} = fit

    assert MenuOptions.fit(groups, []) == %{options: [], missing: ["Ukuran"], dropped?: false}

    # Two answers to "Pilih satu" are none.
    assert MenuOptions.fit(groups, [regular, large]) ==
             %{options: [], missing: ["Ukuran"], dropped?: true}

    # The same answer twice is one.
    assert %{options: [_], missing: [], dropped?: false} =
             MenuOptions.fit(groups, [regular, regular])

    # Sold out, unknown.
    assert %{options: [], missing: ["Ukuran"], dropped?: true} =
             MenuOptions.fit([sold_out(size, large)], [large])

    assert %{options: [_], dropped?: true} = MenuOptions.fit(groups, [regular, -1])

    # A group with nothing left asks nothing.
    gone = size |> sold_out(regular) |> sold_out(large)
    assert MenuOptions.offered([gone, extra]) == [extra]
    assert MenuOptions.fit([gone], [large]) == %{options: [], missing: [], dropped?: true}
    assert MenuOptions.fit([gone], []) == %{options: [], missing: [], dropped?: false}
    assert MenuOptions.fit([], []) == %{options: [], missing: [], dropped?: false}
  end

  test "the defaults are the preselected options that can be had" do
    sugar =
      option_group_fixture(
        name: "Gula",
        options: [%{name: "Normal", preselected: true}, %{name: "Tanpa"}]
      )

    size = option_group_fixture(name: "Ukuran")
    normal = option_id(sugar, "Normal")

    assert MenuOptions.defaults([sugar, size]) == [normal]
    assert MenuOptions.defaults([sold_out(sugar, normal), size]) == []
  end

  test "a note is trimmed, one line and at most 100 characters" do
    assert MenuOptions.clean_note("  es sedikit ") == {:ok, "es sedikit"}
    assert MenuOptions.clean_note("es\nsedikit") == {:ok, "es sedikit"}
    assert MenuOptions.clean_note("  ") == {:ok, nil}
    assert MenuOptions.clean_note(nil) == {:ok, nil}
    assert MenuOptions.clean_note(String.duplicate("a", 100)) == {:ok, String.duplicate("a", 100)}
    assert MenuOptions.clean_note(String.duplicate("a", 101)) == {:error, :note_too_long}
    # One letter on the screen, 101 characters in the database.
    accents = "a" <> String.duplicate("\u0301", 100)
    assert MenuOptions.clean_note(accents) == {:error, :note_too_long}
    assert MenuOptions.clean_note(%{"x" => "y"}) == {:ok, nil}
  end
end
