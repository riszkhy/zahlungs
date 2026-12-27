defmodule ZahlungsWeb.ServiceProductLive.Index do
  @moduledoc """
  "Produk layanan": the platform operator's products with what they cost the
  organization, and the margin its admin puts on them
  (`Zahlungs.Services.CentralCatalog`), one by one or on several ticked ones.
  The cost is the provider's price on the organization's own deposit accounts
  and harga usaha on central services; `words/1` says it either way.

  Below them, on own accounts, are the products the organization once typed
  itself and the operator doesn't have: only taken off sale, put back or
  deleted.

  The popup is one assign, `popup`: nil, or a map of the `offers` it prices,
  the `values` as typed and their `errors`.
  """
  use ZahlungsWeb, :live_view

  alias Zahlungs.{CentralServices, Deposits, Services}
  alias Zahlungs.Services.{Brand, CentralCatalog}
  alias ZahlungsWeb.AmountInput

  @blank %{
    "margin_type" => "amount",
    "margin_value" => "",
    "bill_fee" => "",
    "price_rounding" => "0"
  }

  # The page's address while it was only for central services.
  @impl true
  def mount(_params, _session, %{assigns: %{live_action: :moved}} = socket),
    do: {:ok, push_navigate(socket, to: ~p"/admin/services")}

  def mount(_params, _session, socket) do
    {:ok,
     socket
     |> assign(
       page_title: "Produk layanan",
       category: "",
       search: "",
       offers: [],
       ticked: MapSet.new(),
       popup: nil
     )
     |> load()}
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
      offer -> {:noreply, open_one(socket, offer)}
    end
  end

  def handle_event("open_ticked", _params, socket) do
    case Enum.filter(socket.assigns.offers, &(&1.central_id in socket.assigns.ticked)) do
      [] -> {:noreply, put_flash(socket, :error, "Centang produk yang mau diatur dulu.")}
      [offer] -> {:noreply, open_one(socket, offer)}
      offers -> {:noreply, assign(socket, :popup, popup(offers, @blank))}
    end
  end

  def handle_event("use_default", _params, socket) do
    case CentralCatalog.use_default(
           socket.assigns.current_user,
           MapSet.to_list(socket.assigns.ticked)
         ) do
      {:ok, count} ->
        {:noreply,
         socket
         |> assign(:ticked, MapSet.new())
         |> put_flash(:info, "#{count} produk mengikuti untung bawaan.")
         |> load()}

      {:error, :none_chosen} ->
        {:noreply, put_flash(socket, :error, "Centang produk yang mau dikembalikan dulu.")}

      {:error, reason} ->
        {:noreply, reload(socket, {:error, reason})}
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

    {:noreply, reload(socket, result)}
  end

  def handle_event("sell_unlinked", %{"id" => id, "on" => on}, socket) do
    admin = socket.assigns.current_user
    {:noreply, reload(socket, CentralCatalog.set_unlinked_selling(admin, id, on == "true"))}
  end

  def handle_event("delete_unlinked", %{"id" => id}, socket) do
    {:noreply, reload(socket, CentralCatalog.delete_unlinked(socket.assigns.current_user, id))}
  end

  defp reload(socket, :ok), do: load(socket)

  defp reload(socket, {:error, reason}),
    do: socket |> put_flash(:error, error_message(reason)) |> load()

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

  defp error_message(:not_admin), do: "Hanya admin yang bisa mengatur harga."
  defp error_message(_unavailable), do: "Produknya sudah berubah. Periksa daftarnya lagi."

  defp load(socket) do
    %{current_user: admin, category: category, search: search} = socket.assigns
    filters = [category: category, search: search]
    source = CentralServices.source(admin.organization_id)

    case CentralCatalog.unlinked(admin, filters) do
      {:ok, unlinked} ->
        socket
        |> assign(
          unlinked: unlinked,
          words: words(source),
          default: if(source == "central", do: CentralServices.default_margin()),
          by_hand?: source != "central" and by_hand?()
        )
        |> put_offers(CentralCatalog.offers(admin, filters))

      {:error, :not_admin} ->
        push_navigate(socket, to: ~p"/")
    end
  end

  defp put_offers(socket, {:ok, offers}) do
    ids = MapSet.new(offers, & &1.central_id)

    socket
    |> assign(offers: offers, account?: true, not_sold: nil)
    |> update(:ticked, &MapSet.intersection(&1, ids))
  end

  defp put_offers(socket, {:error, :no_deposit_account}) do
    assign(socket,
      offers: [],
      account?: false,
      not_sold: not_sold(Deposits.any_account?()),
      ticked: MapSet.new()
    )
  end

  # Why nothing can be sold. No new accounts are made, so an organization that
  # never had one reads what "Saldo layanan" says.
  defp not_sold(true = _own_account?),
    do:
      "Belum ada akun deposit yang aktif, jadi layanan belum bisa dijual. Hubungi pengelola Zahlungs."

  defp not_sold(false),
    do: "Layanan belum diaktifkan untuk usaha Anda. Hubungi pengelola Zahlungs."

  # Is a bill's fee ever taken from the margin, as on a bill entered by hand?
  defp by_hand?, do: Enum.any?(Deposits.list_active_accounts(), &(not Deposits.api?(&1)))

  # On central services the organization pays harga usaha from its balance; on
  # its own accounts the provider's price.
  defp words("central") do
    %{
      intro: "Harga usaha dipotong dari saldo setiap kali layanan dijual.",
      cost: "Harga usaha",
      bill: "Harga usaha"
    }
  end

  defp words(_own) do
    %{
      intro:
        "Daftarnya dari pengelola Zahlungs. Modal adalah harga SBI, dipotong dari deposit Anda.",
      cost: "Modal",
      bill: "Total SBI"
    }
  end

  ## The popup

  defp popup(offers, values), do: %{offers: offers, values: values, errors: []}

  defp open_one(socket, offer),
    do: assign(socket, :popup, popup([offer], values(offer, socket.assigns.by_hand?)))

  defp values(%{product: nil}, _by_hand?), do: @blank

  # Of two different fees neither is filled in: saving keeps only one.
  defp values(%{product: product} = offer, by_hand?) do
    fee = unless other_fee(offer, by_hand?), do: product.api_extra_fee

    %{
      "margin_type" => product.margin_type,
      "margin_value" => AmountInput.show(product.margin_value, product.margin_type),
      "bill_fee" => if(fee, do: AmountInput.show(fee), else: ""),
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
  defp preview(%{offers: [%{cost: %Decimal{} = cost} = offer]} = popup) do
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

  defp default_tag(%{product: %{default_margin: true}}), do: " (bawaan)"
  defp default_tag(_offer), do: nil

  # The fee of a bill entered by hand, where that happens and it isn't the api
  # fee (a product from before both were set here); else nil.
  defp other_fee(%{product: %{} = product} = offer, true),
    do: if(bill?(offer), do: fee_by_hand(product))

  defp other_fee(_offer, _by_hand?), do: nil

  defp fee_by_hand(%{margin_type: "percent"} = product),
    do: "#{margin_label(product)} dari tagihan"

  defp fee_by_hand(%{margin_value: fee, api_extra_fee: fee_on_api}) do
    unless Decimal.equal?(fee, fee_on_api), do: "#{format_price(fee)} per bulan"
  end

  defp two_fees([offer], by_hand?) do
    if by_hand = other_fee(offer, by_hand?) do
      "Sekarang #{format_price(offer.product.api_extra_fee)} per bulan lewat API dan " <>
        "#{by_hand} yang dicatat manual. Yang Anda isi berlaku untuk keduanya."
    end
  end

  defp two_fees(_offers, _by_hand?), do: nil

  # What SBI last charged, above the cost shown.
  defp dearer?(%{provider_price: nil}), do: false
  defp dearer?(%{provider_price: price, cost: cost}), do: Decimal.gt?(price, cost)

  defp vendor_status("gangguan"), do: "Gangguan"
  defp vendor_status("kosong"), do: "Kosong"
  defp vendor_status("tidak_ditemukan"), do: "Tidak tersedia"
  defp vendor_status(_normal), do: nil

  # Without a deposit account there is nothing to look through, unless the
  # organization still has products it typed itself.
  defp tools?(assigns), do: assigns.account? or assigns.unlinked != [] or searched?(assigns)

  defp searched?(assigns), do: assigns.search != "" or assigns.category != ""

  # Why the list is empty, or nil.
  defp empty(%{offers: []} = assigns) do
    case {searched?(assigns), assigns} do
      {true, %{unlinked: []}} -> "Tidak ada produk yang cocok."
      {false, %{account?: true}} -> "Pengelola belum menyediakan produk layanan."
      _ -> nil
    end
  end

  defp empty(_assigns), do: nil

  @impl true
  def render(assigns) do
    assigns = assign(assigns, tools?: tools?(assigns), empty: empty(assigns))

    ~H"""
    <div class="md3 -m-6 rounded-xl bg-surface p-4 text-on-surface sm:p-6">
      <div class="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h1 class="text-title-lg">Produk layanan</h1>
          <p :if={@account?} class="mt-1 max-w-xl text-body-md text-on-surface-variant">
            {@words.intro}
            <%= if @default do %>
              Produk yang belum Anda atur dijual dengan untung bawaan {format_price(@default)} dari
              pengelola Zahlungs. Anda bisa mengubahnya kapan saja.
            <% else %>
              Atur untung Anda di atasnya; produk yang belum diatur tidak muncul di kasir.
            <% end %>
          </p>
        </div>
        <div class="flex flex-wrap gap-2">
          <.md_button variant="outlined" navigate={~p"/admin/service-balance"}>Saldo layanan</.md_button>
          <.md_button variant="outlined" navigate={~p"/admin/services/commission"}>
            Komisi kasir
          </.md_button>
          <.md_button
            :if={@tools?}
            variant="outlined"
            href={~p"/admin/services/export.xlsx?#{[category: @category]}"}
          >
            Export Excel
          </.md_button>
        </div>
      </div>

      <form
        :if={@tools?}
        id="service-products-filter"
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

      <p :if={@not_sold} class="mt-6 text-body-md text-on-surface-variant">{@not_sold}</p>

      <p :if={@empty} class="mt-6 text-body-md text-on-surface-variant">{@empty}</p>

      <form :if={@offers != []} id="service-products" phx-change="tick" class="mt-4">
        <div class="flex flex-wrap items-center gap-2">
          <.md_button type="button" phx-click="open_ticked" disabled={MapSet.size(@ticked) == 0}>
            Atur untung ({MapSet.size(@ticked)})
          </.md_button>
          <.md_button
            :if={@default}
            variant="outlined"
            type="button"
            phx-click="use_default"
            disabled={MapSet.size(@ticked) == 0}
            data-confirm={"Untung #{MapSet.size(@ticked)} produk diganti untung bawaan #{format_price(@default)}?"}
          >
            Kembalikan ke bawaan ({MapSet.size(@ticked)})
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
              <.prices offer={offer} words={@words} by_hand?={@by_hand?} />
            </div>
            <div class="mt-1 flex flex-wrap items-center gap-2">
              <.offer_status product={offer.product} />
              <div class="ml-auto flex">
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
            </div>
          </li>
        </ul>
      </form>

      <section :if={@unlinked != []} id="unlinked-products" class="mt-6">
        <h2 class="text-title-md">Belum ada di daftar pusat</h2>
        <p class="mt-1 max-w-xl text-body-md text-on-surface-variant">
          {if @account?, do: "Tetap dijual dengan harga terakhirnya. "}Minta pengelola Zahlungs menambahkan kodenya supaya
          untungnya bisa diatur lagi.
        </p>
        <ul class="mt-2 divide-y divide-outline-variant rounded-md3-lg bg-surface-container-lowest">
          <li :for={product <- @unlinked} id={"unlinked-#{product.id}"} class="px-4 py-3">
            <div class="flex flex-wrap items-start justify-between gap-x-4 gap-y-1">
              <span class="min-w-0 flex-1 basis-56">
                <span class="block break-words text-title-sm">{product.name}</span>
                <span class="block break-words text-body-sm text-on-surface-variant">
                  {category_label(product)} · {product.provider_code || "tanpa kode"}
                </span>
              </span>
              <.prices
                offer={%{category: product.category, cost: product.cost, product: product}}
                words={@words}
                by_hand?={@by_hand?}
              />
            </div>
            <div class="mt-1 flex flex-wrap items-center gap-2">
              <.offer_status product={product} />
              <div class="ml-auto flex">
                <.md_button
                  variant="text"
                  type="button"
                  phx-click="sell_unlinked"
                  phx-value-id={product.id}
                  phx-value-on={to_string(not product.active)}
                >
                  {if product.active, do: "Berhenti jual", else: "Jual lagi"}
                </.md_button>
                <.md_button
                  variant="text"
                  type="button"
                  phx-click="delete_unlinked"
                  phx-value-id={product.id}
                  data-confirm="Hapus produk layanan ini? Transaksi lamanya tetap tersimpan."
                >
                  Hapus
                </.md_button>
              </div>
            </div>
          </li>
        </ul>
      </section>

      <.margin_dialog :if={@popup} popup={@popup} words={@words} by_hand?={@by_hand?} />
    </div>
    """
  end

  attr :offer, :map, required: true
  attr :words, :map, required: true
  attr :by_hand?, :boolean, required: true

  defp prices(assigns) do
    ~H"""
    <div class="tabular-nums sm:text-right">
      <p :if={@offer.product && not bill?(@offer)} class="text-title-sm">
        Harga jual {format_price(price(@offer))}
      </p>
      <p :if={@offer.product && bill?(@offer)} class="text-title-sm">
        {@words.bill} + {format_price(@offer.product.api_extra_fee)} per bulan{default_tag(@offer)}
      </p>
      <p :if={other_fee(@offer, @by_hand?)} class="text-body-sm text-on-surface-variant">
        Dicatat manual: + {other_fee(@offer, @by_hand?)}
      </p>
      <p class="text-body-sm text-on-surface-variant">
        <span :if={not bill?(@offer)} class="whitespace-nowrap">
          {@words.cost} {format_price(@offer.cost)}
        </span>
        <span :if={bill?(@offer)}>{@words.cost} mengikuti tagihan</span>
        <span :if={@offer.product && not bill?(@offer)} class="whitespace-nowrap">
          · Untung {margin_label(@offer.product)}{default_tag(@offer)}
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
    <.md_badge :if={@product && dearer?(@product)} tone="warning">Modal SBI naik</.md_badge>
    """
  end

  attr :popup, :map, required: true
  attr :words, :map, required: true
  attr :by_hand?, :boolean, required: true

  defp margin_dialog(assigns) do
    offers = assigns.popup.offers

    assigns =
      assign(assigns,
        values: assigns.popup.values,
        errors: assigns.popup.errors,
        fixed?: not Enum.all?(offers, &bill?/1),
        bills?: Enum.any?(offers, &bill?/1),
        preview: preview(assigns.popup),
        two_fees: two_fees(offers, assigns.by_hand?)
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
          options={[{"Rupiah", "amount"}, {"Persen dari #{String.downcase(@words.cost)}", "percent"}]}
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
        <p :if={@two_fees} class="text-body-sm text-on-surface-variant">{@two_fees}</p>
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
          Kalau {String.downcase(@words.cost)} berubah, harga jual ikut berubah.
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
