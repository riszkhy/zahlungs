defmodule ZahlungsWeb.TableOrderHTML do
  use ZahlungsWeb, :html

  alias Zahlungs.MenuOptions
  alias ZahlungsWeb.{AmountInput, TableOrderForm}

  embed_templates "table_order_html/*"

  attr :row, :map, required: true

  # A menu item's photo, name and price.
  defp heading(assigns) do
    ~H"""
    <img
      :if={@row.product.image_url}
      src={@row.product.image_url}
      alt=""
      class="h-14 w-14 shrink-0 rounded-md3-sm object-cover"
    />
    <span class="min-w-0 flex-1">
      <span class="block text-body-lg">{@row.product.name}</span>
      <span class="block text-body-md text-on-surface-variant">
        {if @row.from?, do: "mulai "}{format_money(@row.price)}
      </span>
    </span>
    """
  end

  attr :key, :string, required: true
  attr :entry, :map, required: true
  attr :label, :string, required: true

  # Text, checked by the server: inside a closed part the browser would stop
  # the form on a wrong number without being able to show it.
  defp quantity(assigns) do
    ~H"""
    <input
      type="text"
      name={"items[#{@key}][quantity]"}
      value={@entry.quantity}
      inputmode="numeric"
      maxlength="2"
      autocomplete="off"
      placeholder="0"
      aria-label={@label}
      class="w-16 shrink-0 rounded-md3-sm border border-outline bg-surface p-2 text-center"
    />
    """
  end

  attr :key, :string, required: true
  attr :entry, :map, required: true

  defp note(assigns) do
    ~H"""
    <label class="block text-body-md">
      Catatan
      <input
        type="text"
        name={"items[#{@key}][note]"}
        value={@entry.note}
        maxlength={MenuOptions.max_note()}
        autocomplete="off"
        placeholder="es sedikit"
        class="mt-1 w-full rounded-md3-sm border border-outline bg-surface p-3"
      />
    </label>
    """
  end

  attr :group, :map, required: true
  attr :key, :string, required: true
  attr :entry, :map, required: true

  defp choices(assigns) do
    ~H"""
    <fieldset>
      <legend class="text-title-sm">
        {@group.name}
        <span class="text-body-sm text-on-surface-variant">
          {if @group.kind == "one", do: "(pilih satu)", else: "(boleh beberapa)"}
        </span>
      </legend>
      <div class="mt-1 flex flex-wrap gap-2">
        <label
          :for={option <- @group.options}
          class="flex min-h-[44px] cursor-pointer items-center gap-2 rounded-md3-sm border border-outline-variant px-3 text-body-md has-[:checked]:border-primary has-[:checked]:bg-secondary-container has-[:checked]:text-on-secondary-container"
        >
          <input
            type={if @group.kind == "one", do: "radio", else: "checkbox"}
            name={"items[#{@key}][pick][#{@group.id}]" <> if(@group.kind == "one", do: "", else: "[]")}
            value={option.id}
            checked={option.id in @entry.picks}
            class="h-5 w-5 shrink-0 accent-primary"
          />
          <span>
            {option.name}
            <span :if={Decimal.gt?(option.price, 0)}>+{AmountInput.show_whole(option.price)}</span>
          </span>
        </label>
      </div>
    </fieldset>
    """
  end
end
