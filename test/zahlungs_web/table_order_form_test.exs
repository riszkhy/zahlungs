defmodule ZahlungsWeb.TableOrderFormTest do
  use ExUnit.Case, async: true

  alias Zahlungs.MenuOptions.{Group, Option}
  alias ZahlungsWeb.TableOrderForm, as: Form

  defp groups do
    [
      %Group{
        id: 5,
        name: "Gula",
        kind: "one",
        options: [
          %Option{id: 51, name: "Normal", preselected: true},
          %Option{id: 52, name: "Tanpa"}
        ]
      }
    ]
  end

  defp read(items), do: Form.read(%{"name" => "Budi", "items" => items})

  test "reads entries by their key, in order" do
    form =
      read(%{
        "12-10" => %{"quantity" => "3"},
        "12-2" => %{
          "quantity" => "1",
          "note" => "es",
          "pick" => %{"5" => "52", "7" => ["", "71"]}
        },
        "12" => %{"quantity" => "1", "pick" => %{"5" => "51"}, "was" => "51"},
        "9" => %{"quantity" => "2"}
      })

    assert form.name == "Budi"

    assert Form.entries(form, 12, groups()) == [
             {"12", %{quantity: "1", note: "", picks: [51], was: [51]}},
             {"12-2", %{quantity: "1", note: "es", picks: [52, 71], was: []}},
             {"12-10", %{quantity: "3", note: "", picks: [], was: []}}
           ]

    assert Form.lines(form) == [
             %{product_id: 9, quantity: "2", note: "", option_ids: []},
             %{product_id: 12, quantity: "1", note: "", option_ids: [51]},
             %{product_id: 12, quantity: "1", note: "es", option_ids: [52, 71]},
             %{product_id: 12, quantity: "3", note: "", option_ids: []}
           ]
  end

  test "an untouched menu item has one entry with the defaults" do
    untouched = [{"12", %{quantity: "", note: "", picks: [51], was: [51]}}]
    assert Form.entries(Form.read(%{}), 12, groups()) == untouched

    # Also when the page showed another default: it is drawn as if new.
    form = read(%{"12" => %{"quantity" => "", "pick" => %{"5" => "52"}, "was" => "52"}})
    assert Form.entries(form, 12, groups()) == untouched
  end

  test "lines/1 leaves out what nobody touched, whatever the defaults are now" do
    lines = fn entry -> Form.lines(read(%{"12" => entry})) end
    shown = %{"quantity" => "", "note" => " ", "pick" => %{"5" => "51"}, "was" => "51"}
    assert lines.(shown) == []
    assert lines.(%{shown | "quantity" => "0"}) == []
    assert lines.("") == []

    assert [%{option_ids: [51], quantity: "1"}] = lines.(%{shown | "quantity" => "1"})
    assert [%{option_ids: [51], note: "es"}] = lines.(%{shown | "note" => "es"})
    assert [%{option_ids: [52], quantity: ""}] = lines.(%{shown | "pick" => %{"5" => "52"}})
    both = %{"5" => "51", "7" => ["71"]}
    assert [%{option_ids: [51, 71]}] = lines.(%{shown | "pick" => both})
  end

  test "a page from before options sends plain quantities" do
    form = read(%{"12" => "2"})
    assert [{"12", %{quantity: "2", picks: [51]}}] = Form.entries(form, 12, groups())
    assert [%{product_id: 12, quantity: "2", option_ids: []}] = Form.lines(form)
  end

  test "more/2 adds an entry and keeps the others" do
    form = read(%{"12" => %{"quantity" => "1", "pick" => %{"5" => "52"}}}) |> Form.more("12")

    assert Form.entries(form, 12, groups()) == [
             {"12", %{quantity: "1", note: "", picks: [52], was: []}},
             {"12-2", %{quantity: "", note: "", picks: [51], was: [51]}}
           ]

    assert Form.read(%{}) |> Form.more("12") |> Form.entries(12, groups()) |> length() == 2
    full = Enum.reduce(1..30, form, fn _, form -> Form.more(form, "12") end)
    assert length(Form.entries(full, 12, groups())) == 20
    for odd <- ["x", "", "-1", %{"a" => "b"}, nil], do: assert(Form.more(form, odd) == form)
  end

  test "open?/2 when something was typed or chosen there" do
    open? = fn entry -> Form.open?(read(%{"12" => entry}), 12) end
    refute Form.open?(Form.read(%{}), 12)
    refute open?.(%{"quantity" => "", "pick" => %{"5" => "51"}, "was" => "51"})
    refute open?.(%{"quantity" => "0", "pick" => %{"5" => "51"}, "was" => "51"})
    assert open?.(%{"quantity" => "1", "pick" => %{"5" => "51"}, "was" => "51"})
    assert open?.(%{"quantity" => "", "pick" => %{"5" => "52"}, "was" => "51"})
    assert open?.(%{"quantity" => "", "note" => "es"})
    assert Form.read(%{}) |> Form.more("12") |> Form.open?(12)
  end

  test "crafted params are read as nothing" do
    for params <- [
          %{"items" => "x", "name" => ["a"]},
          %{"items" => ["1"]},
          %{
            "items" => %{"abc" => "1", "12-0" => "1", "12-21" => "1", "12-x" => "1", "-1" => "1"}
          },
          %{"items" => %{"99999999999999999999999" => "1"}},
          %{"items" => %{String.duplicate("9", 400_000) => "1"}},
          %{"items" => %Plug.Upload{path: "x", filename: "x"}}
        ] do
      assert %{name: "", entries: entries} = Form.read(params)
      assert entries == %{}
    end

    odd = %{
      "quantity" => ["1"],
      "note" => %{"a" => "b"},
      "pick" => %{"5" => %{"x" => "y"}, "6" => "z"}
    }

    assert [{"12", %{quantity: "", note: "", picks: []}}] =
             Form.entries(read(%{"12" => odd}), 12, [])

    odd = %{"quantity" => "1", "pick" => "5", "was" => %{"a" => "b"}}
    assert [{"12", %{picks: [], was: []}}] = Form.entries(read(%{"12" => odd}), 12, groups())

    file = %Plug.Upload{path: "x", filename: "x"}
    assert Form.lines(read(%{"12" => file, "13" => %{"pick" => file, "was" => file}})) == []
  end

  test "a crafted form with very many entries is cut short" do
    form = read(Map.new(1..5000, &{"#{&1}", "1"}))
    assert map_size(form.entries) == 1000
  end
end
