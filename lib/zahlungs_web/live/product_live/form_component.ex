defmodule ZahlungsWeb.ProductLive.FormComponent do
  use ZahlungsWeb, :live_component

  alias Zahlungs.{Catalog, MenuOptions}
  alias ZahlungsWeb.AmountInput

  @impl true
  def render(assigns) do
    ~H"""
    <div>
      <.header>{@title}</.header>

      <.form
        for={@form}
        id="product-form"
        phx-target={@myself}
        phx-change="validate"
        phx-submit="save"
      >
        <%= if @action == :edit do %>
          <.input field={@form[:sku]} type="text" label="SKU" readonly />
        <% else %>
          <div class="mt-4">
            <span class="block text-gray-600 dark:text-gray-200 text-sm font-medium mb-1">SKU</span>
            <p class="text-sm text-gray-500">
              Auto-generated on save: 3 category consonants + counter (e.g. <code>DRN001</code>).
            </p>
          </div>
        <% end %>

        <fieldset class="mt-4">
          <legend class="block text-sm font-semibold leading-6 text-zinc-800">Jenis produk</legend>
          <div class="mt-1 flex flex-wrap gap-3">
            <label
              :for={{value, label} <- [{"goods", "Barang (punya stok)"}, {"menu", "Menu (tanpa stok)"}]}
              class="flex cursor-pointer items-center gap-2 rounded-full border border-zinc-300 px-3 py-1 text-sm has-[:checked]:border-zinc-900 has-[:checked]:bg-zinc-50"
            >
              <input type="radio" name="product[kind]" value={value} checked={kind(@form) == value} />
              {label}
            </label>
          </div>
          <p :if={menu?(@form)} class="mt-1 text-xs text-gray-500">
            Menu tidak punya stok, barcode, atau titip jual. Foto disarankan untuk tampil di kasir.
          </p>
        </fieldset>

        <.input field={@form[:name]} type="text" label="Name" required />

        <%= unless menu?(@form) do %>
        <.input field={@form[:barcode]} type="text" label="Barcode" />
        <button
          type="button"
          id="barcode-scan-toggle"
          phx-click="toggle_barcode_scan"
          phx-target={@myself}
          class="mt-1 text-sm text-blue-600 hover:underline"
        >
          {if @scanning, do: "■ Stop camera", else: "📷 Scan barcode with camera"}
        </button>
        <div :if={@scanning} class="mt-2">
          <video
            id="product-barcode-scanner"
            phx-hook="BarcodeInput"
            phx-update="ignore"
            data-target={@form[:barcode].id}
            autoplay
            muted
            class="w-full max-w-xs rounded border border-gray-300 bg-black aspect-video"
          >
          </video>
          <p data-scan-status class="mt-1 text-xs text-gray-400">Point the camera at a barcode.</p>
        </div>
        <% end %>

        <.input field={@form[:description]} type="textarea" label="Description" />

        <div :if={not menu?(@form)} class="rounded-lg border border-gray-200 p-3 mt-4">
          <.input field={@form[:consignment]} type="checkbox" label="Konsinyasi (titip jual)" />
          <.input
            :if={consignment?(@form)}
            field={@form[:supplier_id]}
            type="select"
            label="Supplier (pemilik barang)"
            prompt="— pilih supplier —"
            options={@supplier_options}
          />
          <p :if={consignment?(@form)} class="mt-1 text-xs text-gray-500">
            Harga beli di bawah = harga titip yang dibayar ke supplier per unit terjual.
          </p>
        </div>

        <div class="grid grid-cols-1 sm:grid-cols-2 gap-6">
          <.money_field
            field={@form[:purchase_price]}
            id="purchase-price-input"
            label={if consignment?(@form), do: "Harga titip (bayar ke supplier)", else: "Purchase price (Harga Beli)"}
          />
          <.input field={@form[:margin_percent]} type="number" label="Margin (%)" step="0.01" min="0" />
        </div>

        <div class="grid grid-cols-1 sm:grid-cols-2 gap-6">
          <.money_field
            field={@form[:price]}
            id="selling-price-input"
            label="Selling price (auto from purchase + margin)"
          />
          <%!-- Stock is per store: this is the stock of the store picked in the navbar. --%>
          <.input
            :if={@scope.store && not menu?(@form)}
            field={@form[:stock]}
            type="number"
            label={"Stock di #{@scope.store.name}"}
            min="0"
            required
          />
          <p :if={is_nil(@scope.store) and not menu?(@form)} class="mt-2 text-sm text-amber-700">
            Stok diatur per toko: pilih satu toko di menu atas untuk mengubahnya.
          </p>
        </div>

        <%!-- The option groups the cashier is asked about (Pilihan menu). --%>
        <fieldset :if={menu?(@form) and @option_groups != []} class="mt-4">
          <legend class="block text-sm font-semibold leading-6 text-zinc-800">Pilihan</legend>
          <input type="hidden" name="product[option_group_ids][]" value="" />
          <div class="mt-1 flex flex-wrap gap-x-4 gap-y-1">
            <label :for={group <- @option_groups} class="flex min-h-[44px] cursor-pointer items-center gap-2 text-sm">
              <input
                type="checkbox"
                name="product[option_group_ids][]"
                value={group.id}
                checked={group.id in @option_group_ids}
              />
              <span>
                {group.name}
                <span class="text-gray-500">({MenuOptions.label(group.options)})</span>
              </span>
            </label>
          </div>
          <.error :for={{:option_group_ids, error} <- @form.errors}>{translate_error(error)}</.error>
        </fieldset>

        <.input
          field={@form[:category_id]}
          type="select"
          label="Category"
          prompt="— none —"
          options={@category_options}
        />
        <%!-- The photo: picked on the phone, shrunk by the PhotoResize hook,
             handed to the "photo" upload; or a typed link. --%>
        <div id="product-photo" phx-hook="PhotoResize" data-upload="photo" class="mt-4">
          <span class="block text-sm font-semibold leading-6 text-zinc-800">Foto</span>
          <div class="mt-1 flex items-start gap-3">
            <div class="flex h-20 w-20 shrink-0 items-center justify-center overflow-hidden rounded-lg border border-zinc-200 bg-zinc-50 text-zinc-400">
              <.live_img_preview
                :for={entry <- @uploads.photo.entries}
                entry={entry}
                class="h-full w-full object-cover"
              />
              <img
                :if={@uploads.photo.entries == [] and shown_photo(@product, @remove_photo)}
                src={shown_photo(@product, @remove_photo)}
                alt=""
                class="h-full w-full object-cover"
              />
              <span :if={@uploads.photo.entries == [] and is_nil(shown_photo(@product, @remove_photo))}>
                —
              </span>
            </div>
            <div class="min-w-0">
              <div class="flex flex-wrap gap-2">
                <label class="cursor-pointer rounded-lg border border-zinc-300 px-3 py-1 text-sm hover:bg-zinc-50">
                  Pilih foto
                  <input type="file" accept="image/*" data-photo-picker class="hidden" />
                </label>
                <button
                  :if={@uploads.photo.entries != [] or shown_photo(@product, @remove_photo)}
                  type="button"
                  phx-click="remove_photo"
                  phx-target={@myself}
                  class="rounded-lg px-3 py-1 text-sm text-red-700 hover:bg-red-50"
                >
                  Hapus foto
                </button>
              </div>
              <.live_file_input upload={@uploads.photo} class="hidden" />
              <p :if={@pending_photo} class="mt-1 text-xs text-amber-700">
                Foto yang dipilih belum tersimpan; akan disimpan bersama produk.
              </p>
              <p class="mt-1 text-xs text-gray-500">JPG, PNG atau WebP. Dikecilkan otomatis.</p>
              <.error :for={message <- photo_errors(@uploads.photo)}>{message}</.error>
            </div>
          </div>
          <label class="mt-2 block text-xs text-gray-500">
            atau pakai link gambar
            <input
              type="text"
              name="product[image_link]"
              value={typed_link(@product, @remove_photo)}
              placeholder="https://..."
              class="form-control mt-1"
            />
          </label>
          <.error :for={message <- Enum.map(@form[:image_url].errors, &translate_error/1)}>
            {message}
          </.error>
        </div>
        <.input field={@form[:active]} type="checkbox" label="Active" />

        <div class="mt-6">
          <.button phx-disable-with="Saving...">Save Product</.button>
        </div>
      </.form>
    </div>
    """
  end

  # A thousands-formatted money input (integer Rupiah). The visible value is
  # formatted client-side by the MoneyInput hook; the form submits the formatted
  # string and the server reads it (see read_money/1).
  attr :field, Phoenix.HTML.FormField, required: true
  attr :id, :string, required: true
  attr :label, :string, required: true

  defp money_field(assigns) do
    ~H"""
    <div class="mt-4">
      <.label for={@id}>{@label}</.label>
      <input
        type="text"
        id={@id}
        name={@field.name}
        value={money_str(@field.value)}
        phx-hook="MoneyInput"
        data-strict
        phx-update="ignore"
        inputmode="numeric"
        class="form-control"
      />
      <.error :for={msg <- Enum.map(@field.errors, &translate_error/1)}>{msg}</.error>
    </div>
    """
  end

  # Renders any money value as a plain integer string (no separators/decimals)
  # for the initial input value.
  defp money_str(nil), do: ""
  defp money_str(""), do: ""

  defp money_str(%Decimal{} = d) do
    d |> Decimal.round(0) |> Decimal.to_integer() |> Integer.to_string()
  end

  defp money_str(n) when is_integer(n), do: Integer.to_string(n)

  defp money_str(s) when is_binary(s) do
    case Decimal.parse(s) do
      {d, _} -> money_str(d)
      :error -> ""
    end
  end

  @impl true
  def update(%{product: product} = assigns, socket) do
    # A menu product's "stock" is only the cap on a sale line (999); if it is
    # turned into goods here, its stock starts at 0, as Catalog sets it.
    product = if product.kind == "menu", do: %{product | stock: 0}, else: product

    {:ok,
     socket
     |> assign(assigns)
     |> assign(:category_options, Catalog.category_options())
     |> assign(:supplier_options, Catalog.supplier_options())
     |> assign_new(:option_groups, fn -> MenuOptions.list_groups() end)
     |> assign_new(:option_group_ids, fn -> group_ids(product) end)
     |> assign_new(:scanning, fn -> false end)
     |> assign_new(:remove_photo, fn -> false end)
     |> assign_new(:pending_photo, fn -> nil end)
     |> allow_photo_upload()
     |> assign(:form, to_form(Catalog.change_product(product)))}
  end

  defp group_ids(%{id: nil}), do: []

  defp group_ids(%{id: id}),
    do: [id] |> MenuOptions.groups_for() |> Map.get(id, []) |> Enum.map(& &1.id)

  # The ticked groups, as far as the form showed them.
  defp read_groups(socket, %{"option_group_ids" => ids}) when is_list(ids) do
    ids = for id <- ids, is_binary(id), {id, ""} <- [Integer.parse(id)], do: id
    assign(socket, :option_group_ids, ids)
  end

  defp read_groups(socket, _params), do: socket

  # nil leaves them as they are: the form had none to show.
  defp chosen_groups(%{option_groups: []}), do: nil
  defp chosen_groups(%{option_group_ids: ids}), do: ids

  # One photo, checked again by its bytes when saved (Catalog.Photos).
  defp allow_photo_upload(socket) do
    if socket.assigns[:uploads][:photo] do
      socket
    else
      allow_upload(socket, :photo,
        accept: ~w(.jpg .jpeg .png .webp),
        max_entries: 1,
        max_file_size: Zahlungs.Catalog.Photos.max_bytes()
      )
    end
  end

  @doc """
  What happens to the product's photo on save: a picked photo wins, then
  "Hapus foto", else nothing (a typed link, if any, rides in the attrs).
  """
  def photo_choice([bytes | _], _remove?), do: {:upload, bytes}
  def photo_choice([], true), do: :remove
  def photo_choice([], false), do: nil

  # The photo the product shows now: none once "Hapus foto" was pressed.
  defp shown_photo(_product, true), do: nil
  defp shown_photo(%{image_url: url}, false), do: url

  # A typed link goes back into the link field; an uploaded photo doesn't.
  defp typed_link(%{image_url: "http" <> _ = url}, false), do: url
  defp typed_link(_product, _remove?), do: ""

  defp photo_errors(upload) do
    errors = upload_errors(upload) ++ Enum.flat_map(upload.entries, &upload_errors(upload, &1))
    errors |> Enum.map(&photo_error/1) |> Enum.uniq()
  end

  defp photo_error(:too_large), do: "Foto terlalu besar (maks. 1 MB)."
  defp photo_error(:not_accepted), do: "Foto harus JPG, PNG atau WebP."
  defp photo_error(:too_many_files), do: "Pilih satu foto saja."
  defp photo_error(_other), do: "Foto tidak bisa diunggah. Coba lagi."

  @impl true
  def handle_event("remove_photo", _params, socket) do
    socket =
      Enum.reduce(socket.assigns.uploads.photo.entries, socket, fn entry, socket ->
        cancel_upload(socket, :photo, entry.ref)
      end)

    {:noreply, assign(socket, remove_photo: true, pending_photo: nil)}
  end

  def handle_event("toggle_barcode_scan", _params, socket) do
    {:noreply, assign(socket, :scanning, not socket.assigns.scanning)}
  end

  @impl true
  def handle_event("validate", %{"product" => params} = unsigned, socket) do
    socket = read_groups(socket, params)
    {params, unclear} = read_money(params)
    params = recalculate(params, unsigned["_target"])
    socket = assign_changeset(socket, params, unclear)

    # An unclear selling price stays as typed.
    {:noreply,
     if(unclear == [],
       do: maybe_push_price(socket, unsigned["_target"], params),
       else: socket
     )}
  end

  def handle_event("save", %{"product" => params}, socket) do
    socket = read_groups(socket, params)

    case read_money(params) do
      {params, []} -> save(socket, params)
      {params, unclear} -> {:noreply, assign_changeset(socket, params, unclear)}
    end
  end

  defp assign_changeset(socket, params, unclear) do
    changeset = Catalog.change_product(socket.assigns.product, params)

    changeset =
      Enum.reduce(unclear, changeset, fn {field, message}, changeset ->
        Ecto.Changeset.add_error(
          %{changeset | errors: Keyword.delete(changeset.errors, field)},
          field,
          message
        )
      end)

    assign(socket, form: to_form(changeset, action: :validate))
  end

  defp save(socket, params) do
    photos =
      consume_uploaded_entries(socket, :photo, fn %{path: path}, _entry ->
        {:ok, File.read!(path)}
      end)

    # A photo taken out of the upload by a save that failed waits in
    # :pending_photo for the next save; a newly picked one replaces it.
    photos =
      if photos == [] and socket.assigns.pending_photo,
        do: [socket.assigns.pending_photo],
        else: photos

    params = link_param(params)

    # A link typed after "Hapus foto" is the product's new image, not nothing.
    remove? = socket.assigns.remove_photo and not Map.has_key?(params, "image_url")
    photo = photo_choice(photos, remove?)

    save_product(socket, socket.assigns.action, params, photo)
  end

  defp pending_bytes({:upload, bytes}), do: bytes
  defp pending_bytes(_photo), do: nil

  # The link field becomes image_url only when something was typed; an empty
  # field leaves the photo as it is.
  defp link_param(params) do
    case params |> Map.get("image_link", "") |> String.trim() do
      "" -> Map.delete(params, "image_link")
      link -> params |> Map.delete("image_link") |> Map.put("image_url", link)
    end
  end

  # The money inputs submit thousands-separated strings ("12.500"): plain
  # numbers for the changeset and the price math, and the fields that aren't
  # clearly an amount, left blank, with what is wrong.
  defp read_money(params) do
    [:purchase_price, :price]
    |> Enum.filter(&is_binary(params[to_string(&1)]))
    |> Enum.reduce({params, []}, fn field, {params, unclear} ->
      key = to_string(field)

      case AmountInput.strict(params[key]) do
        {:ok, plain} -> {Map.put(params, key, plain), unclear}
        {:error, message} -> {Map.put(params, key, ""), [{field, message} | unclear]}
      end
    end)
  end

  # When purchase price or margin changed, the selling price was recomputed —
  # push the new value to the (hook-managed) selling-price input.
  defp maybe_push_price(socket, target, params)
       when target in [["product", "purchase_price"], ["product", "margin_percent"]] do
    push_event(socket, "money_set", %{
      id: "selling-price-input",
      value: money_str(params["price"])
    })
  end

  defp maybe_push_price(socket, _target, _params), do: socket

  # Two-way pricing:
  #   * editing purchase price or margin  -> recompute the selling price
  #   * editing the selling price directly -> recompute the margin
  # Both require a positive purchase price; otherwise values are left as typed.
  defp recalculate(params, ["product", "price"]), do: maybe_compute_margin(params)
  defp recalculate(params, ["product", "purchase_price"]), do: maybe_compute_price(params)
  defp recalculate(params, ["product", "margin_percent"]), do: maybe_compute_price(params)
  defp recalculate(params, _target), do: params

  defp maybe_compute_price(params) do
    if positive_number?(params["purchase_price"]) do
      price = Catalog.compute_price(params["purchase_price"], params["margin_percent"])
      # Store as a clean integer string (Rupiah) so the money input/formatting works.
      Map.put(params, "price", money_str(price))
    else
      params
    end
  end

  defp maybe_compute_margin(params) do
    if positive_number?(params["purchase_price"]) do
      margin = Catalog.compute_margin(params["price"], params["purchase_price"])
      Map.put(params, "margin_percent", Decimal.to_string(margin))
    else
      params
    end
  end

  defp positive_number?(value) when is_binary(value) do
    case value |> String.trim() |> Decimal.parse() do
      {d, _} -> Decimal.gt?(d, Decimal.new(0))
      :error -> false
    end
  end

  defp positive_number?(_), do: false

  defp save_product(socket, :edit, params, photo) do
    case Catalog.update_product(socket.assigns.scope, socket.assigns.product, params,
           photo: photo,
           option_group_ids: chosen_groups(socket.assigns)
         ) do
      {:ok, product} ->
        notify_parent({:saved, product})

        {:noreply,
         socket
         |> assign(:pending_photo, nil)
         |> put_flash(:info, "Product updated successfully")
         |> push_patch(to: socket.assigns.patch)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: to_form(changeset), pending_photo: pending_bytes(photo))}
    end
  end

  defp save_product(socket, :new, params, photo) do
    case Catalog.create_product(socket.assigns.scope, params,
           photo: photo,
           option_group_ids: chosen_groups(socket.assigns)
         ) do
      {:ok, product} ->
        notify_parent({:saved, product})

        {:noreply,
         socket
         |> assign(:pending_photo, nil)
         |> put_flash(:info, "Product created successfully")
         |> push_patch(to: socket.assigns.patch)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: to_form(changeset), pending_photo: pending_bytes(photo))}
    end
  end

  # Is the consignment checkbox currently on? Handles both the cast boolean value
  # and the raw "true"/"false" form param string.
  # The kind chosen in the form ("goods" unless it says "menu").
  defp kind(form) do
    case form[:kind].value do
      "menu" -> "menu"
      _goods -> "goods"
    end
  end

  defp menu?(form), do: kind(form) == "menu"

  defp consignment?(form) do
    case form[:consignment].value do
      true -> true
      "true" -> true
      _ -> false
    end
  end

  defp notify_parent(msg), do: send(self(), {__MODULE__, msg})
end
