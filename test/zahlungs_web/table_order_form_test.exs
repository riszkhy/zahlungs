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
        "12" => %{"quantity" => "", "pick" => %{"5" => "51"}},
        "9" => %{"quantity" => "2"}
      })

    assert form.name == "Budi"

    assert Form.entries(form, 12, groups()) == [
             {"12", %{quantity: "", note: "", picks: [51]}},
             {"12-2", %{quantity: "1", note: "es", picks: [52, 71]}},
             {"12-10", %{quantity: "3", note: "", picks: []}}
           ]

    assert Form.lines(form) == [
             %{product_id: 9, quantity: "2", note: "", option_ids: []},
             %{product_id: 12, quantity: "", note: "", option_ids: [51]},
             %{product_id: 12, quantity: "1", note: "es", option_ids: [52, 71]},
             %{product_id: 12, quantity: "3", note: "", option_ids: []}
           ]
  end

  test "an untouched menu item has one entry with the defaults" do
    assert Form.entries(Form.read(%{}), 12, groups()) == [
             {"12", %{quantity: "", note: "", picks: [51]}}
           ]
  end

  test "a page from before options sends plain quantities" do
    form = read(%{"12" => "2"})
    assert [{"12", %{quantity: "2", picks: [51]}}] = Form.entries(form, 12, groups())
    assert [%{product_id: 12, quantity: "2", option_ids: []}] = Form.lines(form)
  end

  test "more/2 adds an entry and keeps the others" do
    form = read(%{"12" => %{"quantity" => "1", "pick" => %{"5" => "52"}}}) |> Form.more("12")

    assert Form.entries(form, 12, groups()) == [
             {"12", %{quantity: "1", note: "", picks: [52]}},
             {"12-2", %{quantity: "", note: "", picks: [51]}}
           ]

    assert Form.read(%{}) |> Form.more("12") |> Form.entries(12, groups()) |> length() == 2
    full = Enum.reduce(1..30, form, fn _, form -> Form.more(form, "12") end)
    assert length(Form.entries(full, 12, groups())) == 20
    for odd <- ["x", "", "-1", %{"a" => "b"}, nil], do: assert(Form.more(form, odd) == form)
  end

  test "open?/3 when something was typed or chosen there" do
    open? = fn entry -> Form.open?(read(%{"12" => entry}), 12, groups()) end
    refute Form.open?(Form.read(%{}), 12, groups())
    refute open?.(%{"quantity" => "", "pick" => %{"5" => "51"}})
    refute open?.(%{"quantity" => "0", "pick" => %{"5" => "51"}})
    assert open?.(%{"quantity" => "1", "pick" => %{"5" => "51"}})
    assert open?.(%{"quantity" => "", "pick" => %{"5" => "52"}})
    assert open?.(%{"quantity" => "", "note" => "es"})
    assert Form.read(%{}) |> Form.more("12") |> Form.open?(12, groups())
  end

  test "crafted params are read as nothing" do
    for params <- [
          %{"items" => "x", "name" => ["a"]},
          %{"items" => ["1"]},
          %{
            "items" => %{"abc" => "1", "12-0" => "1", "12-21" => "1", "12-x" => "1", "-1" => "1"}
          },
          %{"items" => %{"99999999999999999999999" => "1"}}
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

    assert [{"12", %{picks: []}}] = Form.entries(read(%{"12" => %{"pick" => "5"}}), 12, groups())
  end
end
