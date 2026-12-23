defmodule ZahlungsWeb.ServiceProductLive.Central do
  @moduledoc """
  "Produk layanan" of an organization on central services: the platform
  operator's products with harga usaha, and the margin the organization's
  admin puts on them (`Zahlungs.Services.CentralCatalog`), one by one or on
  several ticked ones. An organization on its own accounts has
  `ServiceProductLive.Index` instead.

  The popup is one assign, `popup`: nil, or a map of the `offers` it prices,
  the `values` as typed and their `errors`.
  """
  use ZahlungsWeb, :live_view

  alias Zahlungs.{CentralServices, Services}
  alias Zahlungs.Services.{Brand, CentralCatalog}
  alias ZahlungsWeb.AmountInput

  @blank %{
    "margin_type" => "amount",
    "margin_value" => "",
    "bill_fee" => "",
    "price_rounding" => "0"
  }

  @impl true
  def mount(_params, _session, socket) do
    socket =
      assign(socket,
        page_title: "Produk layanan",
        category: "",
        search: "",
        offers: [],
        ticked: MapSet.new(),
        popup: nil
      )

    if CentralServices.source(socket.assigns.current_user.organization_id) == "central",
      do: {:ok, load(socket)},
      else: {:ok, push_navigate(socket, to: ~p"/admin/services")}
  end

  @impl true
  def handle_event("filter", params, socket) do
    {:noreply,
     socket
     |> assign(category: params["category"] || "", search: params["search"] || "")
     |> load()}
  end

  # An unticked box sends nothing, so what is sent is what is ticked.
  def handle_event("tick", params, socket) do
    sent = params["ids"] || []
    ticked = for %{central_id: id} <- socket.assigns.offers, to_string(id) in sent, do: id
    {:noreply, assign(socket, :ticked, MapSet.new(ticked))}
  end

  def handle_event("tick_all", %{"on" => on}, socket) do
    ids = if on == "true", do: Enum.map(socket.assigns.offers, & &1.central_id), else: []
    {:noreply, assign(socket, :ticked, MapSet.new(ids))}
  end

  def handle_event("open", %{"id" => id}, socket) do
    case Enum.find(socket.assigns.offers, &(to_string(&1.central_id) == to_string(id))) do
      nil -> {:noreply, socket}
      offer -> {:noreply, assign(socket, :popup, popup([offer], values(offer)))}
    end
  end

  def handle_event("open_ticked", _params, socket) do
    case Enum.filter(socket.assigns.offers, &(&1.central_id in socket.assigns.ticked)) do
      [] -> {:noreply, put_flash(socket, :error, "Centang produk yang mau diatur dulu.")}
      [offer] -> {:noreply, assign(socket, :popup, popup([offer], values(offer)))}
      offers -> {:noreply, assign(socket, :popup, popup(offers, @blank))}
    end
  end

  def handle_event("cancel", _params, socket), do: {:noreply, assign(socket, :popup, nil)}

  # An event of a popup that has just closed.
  def handle_event(event, _params, %{assigns: %{popup: nil}} = socket)
      when event in ["change", "save"],
      do: {:noreply, socket}

  # A margin typed as rupiah means something else as a percent.
  def handle_event("change", %{"margin" => params}, socket) do
    before = socket.assigns.popup.values
    values = typed(before, params)

    values =
      if values["margin_type"] == before["margin_type"],
        do: values,
        else: Map.put(values, "margin_value", "")

    {:noreply, assign(socket, :popup, popup(socket.assigns.popup.offers, values))}
  end

  def handle_event("save", %{"margin" => params}, socket) do
    popup = popup(socket.assigns.popup.offers, typed(socket.assigns.popup.values, params))
    socket = assign(socket, :popup, popup)

    case attrs(popup) do
      {attrs, []} -> {:noreply, save(socket, attrs)}
      {_attrs, errors} -> {:noreply, refuse(socket, errors)}
    end
  end

  def handle_event("sell", %{"id" => id, "on" => on}, socket) do
    offer = Enum.find(socket.assigns.offers, &(to_string(&1.central_id) == to_string(id)))

    result =
      if offer,
        do:
          CentralCatalog.set_selling(
            socket.assigns.current_user,
            offer.central_id,
            on == "true"
          ),
        else: {:error, :unavailable}

    case result do
      :ok -> {:noreply, load(socket)}
      {:error, reason} -> {:noreply, socket |> put_flash(:error, error_message(reason)) |> load()}
    end
  end

  defp typed(values, params), do: Map.merge(values, Map.take(params, Map.keys(@blank)))

  defp save(socket, attrs) do
    %{current_user: admin, popup: %{offers: offers}} = socket.assigns

    case CentralCatalog.set_margins(admin, Enum.map(offers, & &1.central_id), attrs) do
      {:ok, _count} ->
        socket
        |> put_flash(:info, "Untung #{subject(offers)} disimpan.")
        |> assign(popup: nil, ticked: MapSet.new())
        |> load()

      {:error, %Ecto.Changeset{errors: errors}} ->
        refuse(socket, for({field, error} <- errors, do: {form_field(field), error}))

      {:error, reason} ->
        socket |> assign(:popup, nil) |> put_flash(:error, error_message(reason)) |> load()
    end
  end

  defp refuse(socket, errors), do: update(socket, :popup, &%{&1 | errors: errors})

  defp form_field(:api_extra_fee), do: :bill_fee
  defp form_field(field), do: field

  defp error_message(:not_central),
    do: "Usaha ini tidak lagi memakai layanan pusat. Muat ulang halaman."

  defp error_message(:not_admin), do: "Hanya admin yang bisa mengatur harga."
  defp error_message(_unavailable), do: "Produknya sudah berubah. Periksa daftarnya lagi."

  defp load(socket) do
    %{current_user: admin, category: category, search: search} = socket.assigns

    case CentralCatalog.offers(admin, category: category, search: search) do
      {:ok, offers} ->
        ids = MapSet.new(offers, & &1.central_id)
        socket |> assign(:offers, offers) |> update(:ticked, &MapSet.intersection(&1, ids))

      {:error, _reason} ->
        push_navigate(socket, to: ~p"/admin/services")
    end
  end

  ## The popup

  defp popup(offers, values), do: %{offers: offers, values: values, errors: []}

  defp values(%{product: nil}), do: @blank

  defp values(%{product: product}) do
    %{
      "margin_type" => product.margin_type,
      "margin_value" => AmountInput.show(product.margin_value, product.margin_type),
      "bill_fee" => AmountInput.show(product.api_extra_fee),
      "price_rounding" => to_string(product.price_rounding)
    }
  end

  # The amounts as plain numbers, only those the products of the popup use.
  defp attrs(%{offers: offers, values: values}) do
    percent? = values["margin_type"] == "percent"

    [
      {:margin_value, percent?, not Enum.all?(offers, &bill?/1)},
      {:bill_fee, false, Enum.any?(offers, &bill?/1)}
    ]
    |> Enum.filter(fn {_field, _percent?, used?} -> used? end)
    |> Enum.reduce({values, []}, fn {field, percent?, _used?}, {attrs, errors} ->
      key = to_string(field)

      case read_amount(values[key], percent?) do
        {:ok, amount} -> {Map.put(attrs, key, amount), errors}
        {:error, message} -> {attrs, [{field, {message, []}} | errors]}
      end
    end)
  end

  defp read_amount(value, true), do: {:ok, AmountInput.typed(value, "percent")}
  defp read_amount(value, false), do: AmountInput.strict(value)

  # The selling price of a single product as the form stands.
  defp preview(%{offers: [%{business_price: %Decimal{} = cost} = offer]} = popup) do
    with {attrs, []} <- attrs(popup),
         %{valid?: true} = changeset <-
           Services.Product.margin_changeset(
             %Services.Product{central_product_id: offer.central_id, category: offer.category},
             Map.drop(attrs, ["bill_fee"])
           ),
         product = %{Ecto.Changeset.apply_changes(changeset) | cost: cost},
         {:ok, %{price: price}} <- Services.price_for(product, nil) do
      price
    else
      _ -> nil
    end
  end

  defp preview(_popup), do: nil

  defp subject([offer]), do: offer.name
  defp subject(offers), do: "#{length(offers)} produk"

  ## Labels

  defp bill?(offer), do: offer.category == "tagihan"

  defp price(%{product: product}) do
    case Services.price_for(product, nil) do
      {:ok, %{price: price}} -> price
      _ -> nil
    end
  end

  defp category_label(%{category: category, operator: operator}) do
    label =
      Enum.find_value(Services.categories(), category, fn {value, label} ->
        if value == category, do: label
      end)

    if operator, do: "#{label} · #{Brand.label(operator)}", else: label
  end

  defp margin_label(%{margin_type: "percent", margin_value: value}),
    do: AmountInput.show(value, "percent") <> "%"

  defp margin_label(%{margin_value: value}), do: format_price(value)

  defp vendor_status("gangguan"), do: "Gangguan"
  defp vendor_status("kosong"), do: "Kosong"
  defp vendor_status("tidak_ditemukan"), do: "Tidak tersedia"
  defp vendor_status(_normal), do: nil

  @impl true
  def render(assigns) do
    ~H"""
    <div class="md3 -m-6 rounded-xl bg-surface p-4 text-on-surface sm:p-6">
      <div class="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h1 class="text-title-lg">Produk layanan</h1>
          <p class="mt-1 max-w-xl text-body-md text-on-surface-variant">
            Harga usaha dipotong dari saldo setiap kali layanan dijual. Atur untung Anda di atasnya;
            produk yang belum diatur tidak muncul di kasir.
          </p>
        </div>
        <div class="flex flex-wrap gap-2">
          <.md_button variant="outlined" navigate={~p"/admin/service-balance"}>Saldo layanan</.md_button>
          <.md_button variant="outlined" navigate={~p"/admin/services/commission"}>
            Komisi kasir
          </.md_button>
          <.md_button
            variant="outlined"
            href={~p"/admin/services/export.xlsx?#{[category: @category]}"}
          >
            Export Excel
          </.md_button>
        </div>
      </div>

      <form
        id="central-offers-filter"
        phx-change="filter"
        phx-submit="filter"
        class="mt-4 flex max-w-2xl flex-wrap items-end gap-3"
      >
        <.md_search
          id="offers-search"
          name="search"
          value={@search}
          placeholder="Cari nama atau kode..."
          aria-label="Cari nama atau kode"
          autocomplete="off"
          phx-debounce="300"
          class="min-w-[14rem] flex-1"
        />
        <.md_text_field
          id="offers-category"
          type="select"
          name="category"
          label="Kategori"
          prompt="Semua kategori"
          options={Enum.map(Services.categories(), fn {value, label} -> {label, value} end)}
          value={@category}
        />
      </form>

      <p :if={@offers == []} class="mt-6 text-body-md text-on-surface-variant">
        {if @search == "" and @category == "",
          do: "Pengelola belum menyediakan produk layanan.",
          else: "Tidak ada produk yang cocok."}
      </p>

      <form :if={@offers != []} id="central-offers" phx-change="tick" class="mt-4">
        <div class="flex flex-wrap items-center gap-2">
          <.md_button type="button" phx-click="open_ticked" disabled={MapSet.size(@ticked) == 0}>
            Atur untung ({MapSet.size(@ticked)})
          </.md_button>
          <.md_button variant="text" type="button" phx-click="tick_all" phx-value-on="true">
            Pilih semua
          </.md_button>
          <.md_button
            :if={MapSet.size(@ticked) > 0}
            variant="text"
            type="button"
            phx-click="tick_all"
            phx-value-on="false"
          >
            Kosongkan
          </.md_button>
        </div>
        <ul class="mt-2 divide-y divide-outline-variant rounded-md3-lg bg-surface-container-lowest">
          <li :for={offer <- @offers} id={"offer-#{offer.central_id}"} class="px-4 py-3">
            <div class="flex flex-wrap items-start justify-between gap-x-4 gap-y-1">
              <label class="flex min-h-[44px] min-w-0 flex-1 basis-56 items-start gap-3">
                <input
                  type="checkbox"
                  id={"tick-#{offer.central_id}"}
                  name="ids[]"
                  value={offer.central_id}
                  checked={offer.central_id in @ticked}
                  class="form-checkbox mt-1"
                />
                <span class="min-w-0">
                  <span class="block break-words text-title-sm">{offer.name}</span>
                  <span class="block break-words text-body-sm text-on-surface-variant">
                    {category_label(offer)} · {offer.provider_code}
                  </span>
                </span>
              </label>
              <.prices offer={offer} />
            </div>
            <div class="mt-1 flex flex-wrap items-center gap-2">
              <.offer_status product={offer.product} />
              <span class="flex-1"></span>
              <.md_button
                :if={offer.product}
                variant="text"
                type="button"
                phx-click="sell"
                phx-value-id={offer.central_id}
                phx-value-on={to_string(not offer.product.active)}
              >
                {if offer.product.active, do: "Berhenti jual", else: "Jual lagi"}
              </.md_button>
              <.md_button
                variant="text"
                type="button"
                phx-click="open"
                phx-value-id={offer.central_id}
              >
                {if offer.product, do: "Ubah untung", else: "Atur untung"}
              </.md_button>
            </div>
          </li>
        </ul>
      </form>

      <.margin_dialog :if={@popup} popup={@popup} />
    </div>
    """
  end

  attr :offer, :map, required: true

  defp prices(assigns) do
    ~H"""
    <div class="text-right tabular-nums">
      <p :if={@offer.product && not bill?(@offer)} class="text-title-sm">
        Harga jual {format_price(price(@offer))}
      </p>
      <p :if={@offer.product && bill?(@offer)} class="text-title-sm">
        Harga usaha + {format_price(@offer.product.api_extra_fee)} per bulan
      </p>
      <p class="text-body-sm text-on-surface-variant">
        <span :if={not bill?(@offer)} class="whitespace-nowrap">
          Harga usaha {format_price(@offer.business_price)}
        </span>
        <span :if={bill?(@offer)}>Harga usaha mengikuti tagihan</span>
        <span :if={@offer.product && not bill?(@offer)} class="whitespace-nowrap">
          · Untung {margin_label(@offer.product)}
        </span>
      </p>
    </div>
    """
  end

  attr :product, :any, required: true

  defp offer_status(assigns) do
    ~H"""
    <.md_badge :if={is_nil(@product)}>Belum diatur</.md_badge>
    <.md_badge :if={@product && @product.active} tone="success">Dijual</.md_badge>
    <.md_badge :if={@product && not @product.active}>Tidak dijual</.md_badge>
    <.md_badge :if={@product && vendor_status(@product.provider_status)} tone="warning">
      {vendor_status(@product.provider_status)}
    </.md_badge>
    """
  end

  attr :popup, :map, required: true

  defp margin_dialog(assigns) do
    offers = assigns.popup.offers

    assigns =
      assign(assigns,
        values: assigns.popup.values,
        errors: assigns.popup.errors,
        fixed?: not Enum.all?(offers, &bill?/1),
        bills?: Enum.any?(offers, &bill?/1),
        preview: preview(assigns.popup)
      )

    ~H"""
    <.md_dialog id="margin-dialog" show on_cancel={JS.push("cancel")}>
      <:title>Atur untung {subject(@popup.offers)}</:title>
      <form id="margin-form" phx-change="change" phx-submit="save" class="mt-4 space-y-3">
        <.md_text_field
          :if={@fixed?}
          id="margin-type"
          type="select"
          name="margin[margin_type]"
          value={@values["margin_type"]}
          label="Jenis untung"
          options={[{"Rupiah", "amount"}, {"Persen dari harga usaha", "percent"}]}
        />
        <%!-- Two fields, so the rupiah one's hook never touches a percent. --%>
        <.md_text_field
          :if={@fixed? and @values["margin_type"] != "percent"}
          id="margin-amount"
          name="margin[margin_value]"
          value={@values["margin_value"]}
          label="Untung per layanan (Rp)"
          inputmode="decimal"
          autocomplete="off"
          phx-hook="MoneyInput"
          data-strict
          errors={translate_errors(@errors, :margin_value)}
        />
        <.md_text_field
          :if={@fixed? and @values["margin_type"] == "percent"}
          id="margin-percent"
          name="margin[margin_value]"
          value={@values["margin_value"]}
          label="Untung per layanan (%)"
          inputmode="decimal"
          autocomplete="off"
          errors={translate_errors(@errors, :margin_value)}
        />
        <.md_text_field
          :if={@bills?}
          id="margin-bill-fee"
          name="margin[bill_fee]"
          value={@values["bill_fee"]}
          label={"Biaya #{if @fixed?, do: "tagihan ", else: ""}per bulan (Rp)"}
          inputmode="decimal"
          autocomplete="off"
          phx-hook="MoneyInput"
          data-strict
          errors={translate_errors(@errors, :bill_fee)}
        />
        <.md_text_field
          id="margin-rounding"
          type="select"
          name="margin[price_rounding]"
          value={@values["price_rounding"]}
          label="Pembulatan harga jual"
          options={ZahlungsWeb.PlatformLive.CentralServices.rounding_options()}
        />
        <p :if={@preview} class="text-title-md tabular-nums">Harga jual {format_price(@preview)}</p>
        <p class="text-body-sm text-on-surface-variant">
          Kalau harga usaha berubah, harga jual ikut berubah.
        </p>
      </form>
      <:actions>
        <.md_button variant="text" type="button" phx-click="cancel">Batal</.md_button>
        <.md_button type="submit" form="margin-form" phx-disable-with="Menyimpan...">Simpan</.md_button>
      </:actions>
    </.md_dialog>
    """
  end
end
