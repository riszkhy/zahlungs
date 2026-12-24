defmodule ZahlungsWeb.OptionGroupLive.Form do
  @moduledoc """
  The form of an option group: what is typed, as plain data, and how it looks.

  Every option row has a `key` that stays with it, so moving, adding or
  removing one never mixes up what was typed in the others. The browser sends
  the rows by key; their order is this form's.
  """
  use ZahlungsWeb, :html

  alias Zahlungs.MenuOptions.Group
  alias ZahlungsWeb.AmountInput

  defstruct group: %Group{},
            name: "",
            kind: "one",
            rows: [],
            preselected: "",
            product_ids: MapSet.new(),
            next_key: 1,
            errors: %{},
            row_errors: %{}

  @doc "The form of a group: a new one starts with two empty rows."
  def new(%Group{id: nil} = group), do: %__MODULE__{group: group} |> add_row() |> add_row()

  def new(%Group{} = group) do
    rows =
      for {option, key} <- Enum.with_index(group.options, 1) do
        %{
          key: to_string(key),
          id: option.id,
          name: option.name,
          price: amount(option.price),
          cost: amount(option.cost),
          sold_out: not option.available
        }
      end

    default = Enum.find_index(group.options, & &1.preselected)

    %__MODULE__{
      group: group,
      name: group.name,
      kind: group.kind,
      rows: rows,
      preselected: if(default, do: to_string(default + 1), else: ""),
      product_ids: MapSet.new(group.product_ids),
      next_key: length(rows) + 1
    }
  end

  defp amount(decimal),
    do: if(Decimal.equal?(decimal, 0), do: "", else: AmountInput.show_whole(decimal))

  @doc """
  What was typed, from the form's params. The errors stay until the next save.

  Rows with a key this form hasn't given out yet are the browser's from before
  a lost connection (LiveView sends the form again to a new page): they come
  back. A key it has given out and doesn't have is a row that was removed.
  """
  def typed(form, params) do
    rows = if is_map(params["rows"]), do: params["rows"], else: %{}
    form = Enum.reduce(new_keys(form, rows), form, &add_row(%{&2 | next_key: &1}))

    %{
      form
      | name: text(params["name"], form.name),
        kind: if(params["kind"] in ~w(one many), do: params["kind"], else: form.kind),
        preselected: text(params["preselected"], form.preselected),
        product_ids: product_ids(params["product_ids"], form.product_ids),
        rows: Enum.map(form.rows, &typed_row(&1, rows[&1.key]))
    }
  end

  defp new_keys(form, rows) do
    keys = for key <- Map.keys(rows), {n, ""} <- [Integer.parse(key)], n >= form.next_key, do: n
    Enum.sort(keys)
  end

  defp typed_row(row, %{} = params) do
    %{
      row
      | name: text(params["name"], row.name),
        price: text(params["price"], row.price),
        cost: text(params["cost"], row.cost),
        sold_out: params["sold_out"] == "true"
    }
  end

  defp typed_row(row, _params), do: row

  defp text(value, _was) when is_binary(value), do: value
  defp text(_value, was), do: was

  defp product_ids(ids, _was) when is_list(ids) do
    for id <- ids, is_binary(id), {id, ""} <- [Integer.parse(id)], into: MapSet.new(), do: id
  end

  defp product_ids(_ids, was), do: was

  def add_row(form) do
    row = %{
      key: to_string(form.next_key),
      id: nil,
      name: "",
      price: "",
      cost: "",
      sold_out: false
    }

    %{form | rows: form.rows ++ [row], next_key: form.next_key + 1}
  end

  def remove_row(form, key) do
    %{
      form
      | rows: Enum.reject(form.rows, &(&1.key == key)),
        preselected: if(form.preselected == key, do: "", else: form.preselected)
    }
  end

  @doc "Moves a row one place `\"up\"` or `\"down\"`; the first and the last stay."
  def move_row(form, key, to) do
    case Enum.find_index(form.rows, &(&1.key == key)) do
      nil ->
        form

      index ->
        {row, rest} = List.pop_at(form.rows, index)
        at = if to == "up", do: max(index - 1, 0), else: index + 1
        %{form | rows: List.insert_at(rest, at, row)}
    end
  end

  @doc "Ticks these menu items, or unticks them when all of them are."
  def tick(form, ids) do
    ids = MapSet.new(ids)

    if MapSet.subset?(ids, form.product_ids),
      do: %{form | product_ids: MapSet.difference(form.product_ids, ids)},
      else: %{form | product_ids: MapSet.union(form.product_ids, ids)}
  end

  @doc """
  What `Zahlungs.MenuOptions.save_group/3` takes, without the rows left empty;
  or the form with what is wrong with its amounts.
  """
  def attrs(form) do
    rows = Enum.reject(form.rows, &blank?/1)
    read = Enum.map(rows, &{&1, AmountInput.strict(&1.price), AmountInput.strict(&1.cost)})

    errors =
      for {row, price, cost} <- read,
          wrong = wrong(price: price, cost: cost),
          wrong != %{},
          into: %{},
          do: {row.key, wrong}

    if errors == %{} do
      {:ok,
       %{
         name: form.name,
         kind: form.kind,
         product_ids: MapSet.to_list(form.product_ids),
         options:
           for {row, {:ok, price}, {:ok, cost}} <- read do
             %{
               id: row.id,
               name: row.name,
               price: price,
               cost: cost,
               preselected: row.key == form.preselected,
               available: not row.sold_out
             }
           end
       }}
    else
      {:error, %{form | errors: %{}, row_errors: errors}}
    end
  end

  defp wrong(amounts),
    do: for({field, {:error, message}} <- amounts, into: %{}, do: {field, [message]})

  defp blank?(row),
    do: row.id == nil and Enum.all?([row.name, row.price, row.cost], &blank_text?/1)

  defp blank_text?(text), do: String.trim(text) == ""

  @doc "The form with what the changeset refused, each message at its field."
  def refused(form, changeset) do
    keys = form.rows |> Enum.reject(&blank?/1) |> Enum.map(& &1.key)

    options =
      changeset
      |> Ecto.Changeset.get_change(:options, [])
      |> Enum.reject(&(&1.action in [:replace, :delete]))

    row_errors =
      for {key, option} <- Enum.zip(keys, options), option.errors != [], into: %{} do
        {key, messages(option.errors)}
      end

    %{form | errors: messages(changeset.errors), row_errors: row_errors}
  end

  defp messages(errors) do
    Enum.group_by(errors, &elem(&1, 0), fn {_field, error} -> translate_error(error) end)
  end

  attr :form, :map, required: true
  attr :menus, :list, required: true, doc: "`{category_name, category_id, [product]}`"

  def option_group_form(assigns) do
    ~H"""
    <form id="option-group-form" phx-change="change" phx-submit="save" class="mt-4 max-w-3xl space-y-6">
      <div class="grid gap-3 sm:grid-cols-2">
        <.md_text_field
          id="group-name"
          name="group[name]"
          value={@form.name}
          label="Nama grup"
          placeholder="Ukuran"
          maxlength="40"
          autocomplete="off"
          errors={@form.errors[:name] || []}
        />
        <.md_text_field
          id="group-kind"
          type="select"
          name="group[kind]"
          value={@form.kind}
          label="Jenis"
          options={Group.kinds()}
          supporting={
            if @form.kind == "one",
              do: "Kasir harus memilih tepat satu.",
              else: "Kasir boleh memilih beberapa, atau tidak sama sekali."
          }
        />
      </div>

      <fieldset>
        <legend class="text-title-md">Pilihan</legend>
        <p class="mt-1 text-body-sm text-on-surface-variant">
          Harga tambahan ditambahkan ke harga menu, modal tambahan ke modalnya. Kosong berarti 0.
        </p>
        <p :for={error <- @form.errors[:options] || []} class="mt-1 text-body-sm text-error">{error}</p>

        <ul class="mt-2 divide-y divide-outline-variant rounded-md3-lg bg-surface-container-lowest">
          <li :for={row <- @form.rows} id={"option-row-#{row.key}"} class="space-y-2 px-4 py-3">
            <div class="grid gap-3 sm:grid-cols-3">
              <.md_text_field
                id={"option-name-#{row.key}"}
                name={"group[rows][#{row.key}][name]"}
                value={row.name}
                label="Nama"
                maxlength="40"
                autocomplete="off"
                errors={row_errors(@form, row, :name)}
              />
              <.md_text_field
                id={"option-price-#{row.key}"}
                name={"group[rows][#{row.key}][price]"}
                value={row.price}
                label="Harga tambahan"
                placeholder="0"
                inputmode="numeric"
                autocomplete="off"
                phx-hook="MoneyInput"
                data-strict
                errors={row_errors(@form, row, :price)}
              />
              <.md_text_field
                id={"option-cost-#{row.key}"}
                name={"group[rows][#{row.key}][cost]"}
                value={row.cost}
                label="Modal tambahan"
                placeholder="0"
                inputmode="numeric"
                autocomplete="off"
                phx-hook="MoneyInput"
                data-strict
                errors={row_errors(@form, row, :cost)}
              />
            </div>
            <p :for={error <- row_errors(@form, row, :preselected)} class="text-body-sm text-error">{error}</p>
            <div class="flex flex-wrap items-center gap-x-4 gap-y-1 text-body-md">
              <label :if={@form.kind == "one"} class="flex min-h-[44px] cursor-pointer items-center gap-2">
                <input
                  type="radio"
                  name="group[preselected]"
                  value={row.key}
                  checked={@form.preselected == row.key}
                  class="h-5 w-5 accent-primary"
                /> Bawaan
              </label>
              <label class="flex min-h-[44px] cursor-pointer items-center gap-2">
                <input
                  type="checkbox"
                  name={"group[rows][#{row.key}][sold_out]"}
                  value="true"
                  checked={row.sold_out}
                  class="h-5 w-5 accent-primary"
                /> Habis
              </label>
              <span class="ml-auto flex">
                <.md_button
                  variant="text"
                  type="button"
                  phx-click={JS.push("move_row", value: %{key: row.key, to: "up"})}
                  aria-label={"Naikkan #{row.name}"}
                >
                  Naik
                </.md_button>
                <.md_button
                  variant="text"
                  type="button"
                  phx-click={JS.push("move_row", value: %{key: row.key, to: "down"})}
                  aria-label={"Turunkan #{row.name}"}
                >
                  Turun
                </.md_button>
                <.md_button
                  variant="text"
                  type="button"
                  phx-click={JS.push("remove_row", value: %{key: row.key})}
                  aria-label={"Hapus #{row.name}"}
                  class="!text-error"
                >
                  Hapus
                </.md_button>
              </span>
            </div>
          </li>
        </ul>
        <div class="mt-2 flex flex-wrap items-center gap-4">
          <.md_button variant="tonal" type="button" phx-click="add_row">Tambah pilihan</.md_button>
          <label :if={@form.kind == "one"} class="flex min-h-[44px] cursor-pointer items-center gap-2 text-body-md">
            <input
              type="radio"
              name="group[preselected]"
              value=""
              checked={@form.preselected == ""}
              class="h-5 w-5 accent-primary"
            /> Tanpa bawaan: kasir selalu memilih
          </label>
        </div>
      </fieldset>

      <fieldset>
        <legend class="text-title-md">Dipakai di ({MapSet.size(@form.product_ids)} menu)</legend>
        <p :for={error <- @form.errors[:product_ids] || []} class="mt-1 text-body-sm text-error">{error}</p>
        <p :if={@menus == []} class="mt-1 text-body-md text-on-surface-variant">
          Belum ada produk berjenis Menu.
        </p>
        <%!-- With every box empty the browser would send nothing at all. --%>
        <input type="hidden" name="group[product_ids][]" value="" />
        <section :for={{category, id, products} <- @menus} class="mt-3">
          <div class="flex items-center gap-2">
            <h3 class="flex-1 text-title-sm">{category}</h3>
            <.md_button
              variant="text"
              type="button"
              phx-click={JS.push("tick_category", value: %{id: id})}
              aria-label={"Pilih semua #{category}"}
            >
              {if Enum.all?(products, &(&1.id in @form.product_ids)), do: "Kosongkan", else: "Pilih semua"}
            </.md_button>
          </div>
          <div class="grid gap-x-4 rounded-md3-lg bg-surface-container-lowest px-4 py-1 sm:grid-cols-2">
            <label :for={product <- products} class="flex min-h-[44px] cursor-pointer items-center gap-3 text-body-md">
              <input
                type="checkbox"
                name="group[product_ids][]"
                value={product.id}
                checked={product.id in @form.product_ids}
                class="h-5 w-5 shrink-0 accent-primary"
              />
              <span class="min-w-0">
                {product.name}
                <span :if={!product.active} class="text-on-surface-variant">(nonaktif)</span>
              </span>
            </label>
          </div>
        </section>
      </fieldset>

      <div class="flex justify-end gap-2">
        <.md_button variant="text" type="button" phx-click={JS.patch(~p"/products/options")}>Batal</.md_button>
        <.md_button type="submit" phx-disable-with="Menyimpan...">Simpan</.md_button>
      </div>
    </form>
    """
  end

  defp row_errors(form, row, field), do: get_in(form.row_errors, [row.key, field]) || []
end
