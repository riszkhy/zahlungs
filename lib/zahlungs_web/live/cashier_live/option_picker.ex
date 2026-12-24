defmodule ZahlungsWeb.CashierLive.OptionPicker do
  @moduledoc """
  The popup that asks for a menu item's options and note, when it is added to
  the cart or changed there (Ubah). Its state is plain data; the cashier screen
  checks the answer against the database before it enters the cart.
  """
  use ZahlungsWeb, :html

  alias Zahlungs.MenuOptions
  alias ZahlungsWeb.AmountInput
  alias ZahlungsWeb.CashierLive.Cart

  defstruct product: nil,
            groups: [],
            chosen: [],
            note: "",
            # The cart line being changed (nil for a new one) and its units.
            line_id: nil,
            quantity: 1,
            which: :all,
            # The line's options that are gone; told as long as the popup is open.
            lost: [],
            error: nil

  @doc "For a new line: the defaults are chosen."
  def new(product, groups),
    do: %__MODULE__{product: product, groups: groups, chosen: MenuOptions.defaults(groups)}

  @doc "For a line of the cart."
  def edit(line, product, groups) do
    fit = MenuOptions.fit(groups, Enum.map(line.options, & &1.id))

    %__MODULE__{
      product: product,
      groups: groups,
      chosen: Enum.map(fit.options, & &1.id),
      lost: Cart.lost(line, fit.options),
      note: line.note || "",
      line_id: line.id,
      quantity: line.quantity
    }
  end

  @doc "What the form sends. No `pick` at all means nothing is ticked."
  def typed(picker, params) do
    %{
      picker
      | chosen: chosen(params["pick"]),
        note: if(is_binary(params["note"]), do: params["note"], else: picker.note),
        which: if(params["scope"] == "one", do: :one, else: :all),
        error: nil
    }
  end

  defp chosen(%{} = pick) do
    for answer <- Map.values(pick),
        id <- List.wrap(if is_map(answer), do: nil, else: answer),
        is_binary(id),
        {id, ""} <- [Integer.parse(id)],
        do: id
  end

  defp chosen(_pick), do: []

  def fit(picker), do: MenuOptions.fit(picker.groups, picker.chosen)

  @doc "How many units the answer is for."
  def units(%{line_id: nil}), do: 1
  def units(%{which: :one}), do: 1
  def units(%{quantity: quantity}), do: quantity

  attr :picker, :map, required: true
  attr :price, :any, required: true, doc: "what the units come to, promotions included"

  def option_picker(assigns) do
    assigns =
      assign(assigns,
        offered: MenuOptions.offered(assigns.picker.groups),
        missing: fit(assigns.picker).missing
      )

    ~H"""
    <.md_dialog id="option-picker" show on_cancel={JS.push("pick_cancel")}>
      <:title>{@picker.product.name}</:title>
      <p class="mt-1 text-body-md text-on-surface-variant">{format_price(@picker.product.price)}</p>
      <p :if={@picker.lost != []} role="alert" class="mt-3 text-body-md text-error">
        {Enum.join(@picker.lost, ", ")} sudah tidak ada.
      </p>
      <form id="option-picker-form" phx-change="pick_change" phx-submit="pick_submit" class="mt-3 space-y-4">
        <fieldset :for={group <- @offered}>
          <legend class="text-title-sm">
            {group.name}
            <span :if={group.kind == "many"} class="text-body-sm text-on-surface-variant">(boleh beberapa)</span>
          </legend>
          <div class="mt-1 flex flex-wrap gap-2">
            <label
              :for={option <- group.options}
              class="flex min-h-[44px] cursor-pointer items-center gap-2 rounded-md3-sm border border-outline-variant px-3 text-body-md has-[:checked]:border-primary has-[:checked]:bg-secondary-container has-[:checked]:text-on-secondary-container"
            >
              <input
                type={if group.kind == "one", do: "radio", else: "checkbox"}
                name={if group.kind == "one", do: "pick[#{group.id}]", else: "pick[#{group.id}][]"}
                value={option.id}
                checked={option.id in @picker.chosen}
                class="h-5 w-5 shrink-0 accent-primary"
              />
              <span>
                {option.name}
                <span :if={Decimal.gt?(option.price, 0)}>+{AmountInput.show_whole(option.price)}</span>
              </span>
            </label>
          </div>
        </fieldset>
        <.md_text_field
          id="option-note"
          name="note"
          value={@picker.note}
          label="Catatan"
          placeholder="es sedikit"
          maxlength={MenuOptions.max_note()}
          autocomplete="off"
          phx-debounce="200"
        />
        <fieldset :if={@picker.line_id && @picker.quantity > 1}>
          <legend class="text-title-sm">Berlaku untuk</legend>
          <div class="mt-1 flex flex-wrap gap-4 text-body-md">
            <label
              :for={{value, label} <- [{"all", "Semua (#{@picker.quantity})"}, {"one", "1 saja"}]}
              class="flex min-h-[44px] cursor-pointer items-center gap-2"
            >
              <input
                type="radio"
                name="scope"
                value={value}
                checked={to_string(@picker.which) == value}
                class="h-5 w-5 accent-primary"
              />
              {label}
            </label>
          </div>
        </fieldset>
      </form>
      <p :if={@picker.error} role="alert" class="mt-3 text-body-md text-error">{@picker.error}</p>
      <p :if={@missing != []} class="mt-3 text-body-md text-on-surface-variant">
        Pilih {Enum.join(@missing, ", ")} dulu.
      </p>
      <:actions>
        <.md_button variant="text" type="button" phx-click="pick_cancel">Batal</.md_button>
        <.md_button type="submit" form="option-picker-form" disabled={@missing != []}>
          {if @picker.line_id, do: "Simpan", else: "Tambah"} · {format_price(@price)}
        </.md_button>
      </:actions>
    </.md_dialog>
    """
  end
end
