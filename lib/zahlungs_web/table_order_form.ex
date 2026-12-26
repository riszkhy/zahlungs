defmodule ZahlungsWeb.TableOrderForm do
  @moduledoc """
  What a customer typed on a table's order page, as plain data. The page has no
  JavaScript, so it is read from the params, changed here and drawn again.

  A menu item has one entry, or more with "Tambah dengan pilihan lain". Their
  keys in the form are `"12"`, `"12-2"`, `"12-3"`… (the product's id).

  An entry's `was` is what the page chose by itself (the defaults it showed):
  only another choice is the customer's, also when an admin changed the defaults
  after the page was opened.
  """

  alias Zahlungs.MenuOptions

  # Entries of one menu item, and of a whole form: more than a menu has, so a
  # crafted form stays cheap.
  @max_entries 20
  @max_form 1000
  @max_id 9_223_372_036_854_775_807

  # entries: %{{product_id, n} => %{quantity, note, picks, was}}; picks nil =
  # the form didn't ask, so the defaults are shown.
  defstruct name: "", entries: %{}

  @doc "Reads the params; what isn't part of the form is left out."
  def read(params) do
    entries =
      for {key, item} <- map(params["items"]), key = key(key), do: {key, entry(item)}

    %__MODULE__{
      name: text(params["name"]),
      entries: entries |> Enum.take(@max_form) |> Map.new()
    }
  end

  defp key(text) do
    {id, n} =
      case String.split(text, "-", parts: 2) do
        [id] -> {id, "1"}
        [id, n] -> {id, n}
      end

    with id when id in 1..@max_id//1 <- whole(id),
         n when n in 1..@max_entries//1 <- whole(n) do
      {id, n}
    else
      _ -> nil
    end
  end

  defp entry(item) when is_map(item) and not is_struct(item) do
    %{
      quantity: text(item["quantity"]),
      note: text(item["note"]),
      picks: picks(item["pick"]),
      was: item["was"] |> text() |> String.split(",") |> ids()
    }
  end

  # A page from before the options sends the quantity alone.
  defp entry(quantity), do: %{blank() | quantity: text(quantity)}

  defp blank, do: %{quantity: "", note: "", picks: nil, was: []}

  defp picks(pick),
    do: pick |> map() |> Enum.sort() |> Enum.flat_map(&List.wrap(elem(&1, 1))) |> ids()

  defp ids(texts), do: for(text <- texts, id = whole(text), do: id)

  # A file sent in a field's place is a struct.
  defp map(value) when is_map(value) and not is_struct(value), do: value
  defp map(_value), do: %{}

  defp text(value) when is_binary(value), do: value
  defp text(_value), do: ""

  # More than 19 digits is no id, and slow to read.
  defp whole(text) when is_binary(text) and byte_size(text) <= 19 do
    case Integer.parse(text) do
      {number, ""} -> number
      _ -> nil
    end
  end

  defp whole(_text), do: nil

  @doc "A menu item's entries as `[{key, entry}]`: at least one, with its picks filled in."
  def entries(form, product_id, groups) do
    typed = for {{^product_id, n}, entry} <- form.entries, do: {n, entry}
    defaults = MenuOptions.defaults(groups)

    for {n, entry} <- if(typed == [], do: [{1, blank()}], else: Enum.sort(typed)) do
      {if(n == 1, do: "#{product_id}", else: "#{product_id}-#{n}"), fill(entry, defaults)}
    end
  end

  # Untouched, or never asked: today's defaults.
  defp fill(entry, defaults) do
    if touched?(entry) and entry.picks,
      do: entry,
      else: %{entry | picks: defaults, was: defaults}
  end

  # Did the customer type or choose something here?
  defp touched?(entry) do
    String.trim(entry.quantity) not in ["", "0"] or String.trim(entry.note) != "" or
      (entry.picks || []) -- entry.was != []
  end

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
  def open?(form, product_id) do
    entries = for {{^product_id, _n}, entry} <- form.entries, do: entry
    length(entries) > 1 or Enum.any?(entries, &touched?/1)
  end

  @doc "The entries as `Zahlungs.TableOrders.place/3` takes them, without the untouched ones."
  def lines(form) do
    for {{product_id, _n}, entry} <- Enum.sort(form.entries), touched?(entry) do
      %{
        product_id: product_id,
        quantity: entry.quantity,
        note: entry.note,
        option_ids: entry.picks || []
      }
    end
  end
end
