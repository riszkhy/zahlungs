defmodule ZahlungsWeb.TableOrderHTML do
  use ZahlungsWeb, :html

  alias Zahlungs.MenuOptions
  alias ZahlungsWeb.{AmountInput, TableOrderForm}

  embed_templates "table_order_html/*"

  attr :row, :map, required: true

  # A menu item's photo, name, price and offers ("Beli 2 gratis 1").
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
      <span
        :for={offer <- @row.offers}
        class="mr-1 mt-1 inline-block rounded-full bg-tertiary-container px-2 py-0.5 text-body-sm text-on-tertiary-container"
      >
        {offer}
      </span>
    </span>
    """
  end

  attr :key, :string, required: true
  attr :entry, :map, required: true
  attr :label, :string, required: true

  # In a closed part the browser would stop the form on a wrong number without
  # being able to show it: there it is text, checked by the server.
  attr :closed, :boolean, default: false

  defp quantity(assigns) do
    ~H"""
    <input
      type={if @closed, do: "text", else: "number"}
      name={"items[#{@key}][quantity]"}
      value={@entry.quantity}
      min={if not @closed, do: "0"}
      max={if not @closed, do: "20"}
      maxlength={if @closed, do: "2"}
      placeholder={if not @closed, do: "0"}
      inputmode="numeric"
      autocomplete="off"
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

  # What an option adds to the item's price on this page, which has the cheapest
  # answer to every "Pilih satu" group in it.
  defp adds(%{kind: "one"} = group, option),
    do: Decimal.sub(option.price, MenuOptions.cheapest([group]))

  defp adds(_group, option), do: option.price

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
            <span :if={Decimal.gt?(adds(@group, option), 0)}>
              +{AmountInput.show_whole(adds(@group, option))}
            </span>
          </span>
        </label>
      </div>
    </fieldset>
    """
  end
end
