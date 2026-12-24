defmodule ZahlungsWeb.TableOrderForm do
  @moduledoc """
  What a customer typed on a table's order page, as plain data. The page has no
  JavaScript, so it is read from the params, changed here and drawn again.

  A menu item has one entry, or more with "Tambah dengan pilihan lain". Their
  keys in the form are `"12"`, `"12-2"`, `"12-3"`… (the product's id).
  """

  alias Zahlungs.MenuOptions

  @max_entries 20
  @max_id 9_223_372_036_854_775_807

  # entries: %{{product_id, n} => %{quantity, note, picks}}; picks nil = the
  # form didn't ask, so the defaults are shown.
  defstruct name: "", entries: %{}

  @doc "Reads the params; what isn't part of the form is left out."
  def read(params) do
    items = if is_map(params["items"]), do: params["items"], else: %{}

    %__MODULE__{
      name: text(params["name"]),
      entries: for({key, item} <- items, key = key(key), into: %{}, do: {key, entry(item)})
    }
  end

  defp key(text) do
    {id, n} =
      case String.split(text, "-", parts: 2) do
        [id] -> {id, "1"}
        [id, n] -> {id, n}
      end

    with {id, ""} when id in 1..@max_id//1 <- Integer.parse(id),
         {n, ""} when n in 1..@max_entries//1 <- Integer.parse(n) do
      {id, n}
    else
      _ -> nil
    end
  end

  defp entry(%{} = item) do
    %{quantity: text(item["quantity"]), note: text(item["note"]), picks: picks(item["pick"])}
  end

  # A page from before the options sends the quantity alone.
  defp entry(quantity), do: %{quantity: text(quantity), note: "", picks: nil}

  defp picks(%{} = pick) do
    for {_group, answer} <- Enum.sort(pick),
        id <- if(is_list(answer), do: answer, else: [answer]),
        is_binary(id),
        {id, ""} <- [Integer.parse(id)],
        do: id
  end

  defp picks(_pick), do: []

  defp text(value) when is_binary(value), do: value
  defp text(_value), do: ""

  @doc "A menu item's entries as `[{key, entry}]`: at least one, with its picks filled in."
  def entries(form, product_id, groups) do
    typed = for {{^product_id, n}, entry} <- form.entries, do: {n, entry}

    for {n, entry} <- if(typed == [], do: [{1, blank()}], else: Enum.sort(typed)) do
      {if(n == 1, do: "#{product_id}", else: "#{product_id}-#{n}"),
       %{entry | picks: entry.picks || MenuOptions.defaults(groups)}}
    end
  end

  defp blank, do: %{quantity: "", note: "", picks: nil}

  @doc "One more entry for a menu item (its id as the form sends it)."
  def more(form, product_id) do
    with true <- is_binary(product_id),
         {id, 1} <- key(product_id) do
      last = Enum.max([1 | for({{^id, n}, _entry} <- form.entries, do: n)])
      entries = Map.put_new(form.entries, {id, 1}, blank())

      if last < @max_entries,
        do: %{form | entries: Map.put(entries, {id, last + 1}, blank())},
        else: form
    else
      _ -> form
    end
  end

  @doc "Whether something was typed or chosen for a menu item: its part is shown open."
  def open?(form, product_id, groups) do
    entries = entries(form, product_id, groups)
    defaults = MenuOptions.defaults(groups)

    length(entries) > 1 or
      Enum.any?(entries, fn {_key, entry} ->
        entry.quantity not in ["", "0"] or entry.note != "" or entry.picks -- defaults != []
      end)
  end

  @doc "The entries as `Zahlungs.TableOrders.place/3` takes them."
  def lines(form) do
    for {{product_id, _n}, entry} <- Enum.sort(form.entries) do
      %{
        product_id: product_id,
        quantity: entry.quantity,
        note: entry.note,
        option_ids: entry.picks || []
      }
    end
  end
end
