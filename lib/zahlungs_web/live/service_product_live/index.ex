defmodule ZahlungsWeb.ServiceProductLive.Index do
  @moduledoc """
  Admin page for PPOB service products: the list with each product's price,
  and the create/edit form with a live price preview. The form lives in this
  view (not a live component) so its preview can be driven in tests.
  """
  use ZahlungsWeb, :live_view

  alias Zahlungs.{CentralServices, Services}
  alias Zahlungs.Services.Brand
  alias Zahlungs.Services.Product
  alias ZahlungsWeb.AmountInput

  # The bill the preview of a tagihan product is shown for.
  @sample_bill Decimal.new(100_000)

  @per_page 25

  @impl true
  def mount(_params, _session, socket) do
    # Its own products are out of sight while it sells the platform operator's.
    if CentralServices.source(socket.assigns.current_user.organization_id) == "central",
      do: {:ok, push_navigate(socket, to: ~p"/admin/services/central")},
      else: mount_own(socket)
  end

  defp mount_own(socket) do
    {:ok,
     socket
     |> assign(page_title: "Produk layanan", category: "", operator: "")
     |> assign(page: 1, per_page: @per_page)
     |> assign(catalog_account: Services.catalog_account(), catalog: [], price_rows: nil)
     |> load_products()}
  end

  @impl true
  def handle_params(params, _url, socket) do
    {:noreply, apply_action(socket, socket.assigns.live_action, params)}
  end

  defp apply_action(socket, :index, _params),
    do: assign(socket, product: nil, form: nil, preview: nil)

  defp apply_action(socket, :new, _params) do
    socket |> assign(:product, %Product{category: "pulsa"}) |> change(%{})
  end

  defp apply_action(socket, :edit, %{"id" => id}) do
    socket |> assign(:product, Services.get_product!(id)) |> change(%{})
  end

  @impl true
  # Token PLN and bills have no operator: choosing one of them drops the
  # operator filter.
  def handle_event("filter", %{"category" => category} = params, socket) do
    operator = if operator_filter?(category), do: params["operator"] || "", else: ""

    {:noreply,
     socket |> assign(category: category, operator: operator, page: 1) |> load_products()}
  end

  def handle_event("page", %{"to" => to}, socket) do
    {:noreply, socket |> assign(:page, max(1, to_int(to))) |> load_products()}
  end

  def handle_event("validate", %{"product" => params}, socket) do
    {params, unclear} = typed(params)
    {:noreply, change(socket, params, :validate, unclear)}
  end

  def handle_event("save", %{"product" => params}, socket) do
    case typed(params) do
      {params, unclear} when unclear == %{} -> save(socket, params)
      {params, unclear} -> {:noreply, change(socket, params, :validate, unclear)}
    end
  end

  # The vendor's price list, searched while the form is open.
  def handle_event("search_catalog", %{"q" => query}, socket) do
    case Services.search_catalog(socket.assigns.catalog_account, query) do
      {:ok, items} ->
        {:noreply, assign(socket, :catalog, items)}

      {:error, :unavailable} ->
        {:noreply,
         socket
         |> assign(:catalog, [])
         |> put_flash(:error, "Daftar harga SBI tidak bisa diambil.")}
    end
  end

  # Fills the form from a catalog item; the admin can still change anything.
  def handle_event("pick_catalog", %{"code" => code}, socket) do
    case Enum.find(socket.assigns.catalog, &(&1.code == code)) do
      nil ->
        {:noreply, socket}

      item ->
        params =
          socket.assigns.form.params
          |> Map.merge(%{"name" => item.name, "provider_code" => item.code})
          |> put_if("category", item.category_hint)
          |> put_if("operator", item.brand)
          |> put_if(
            "cost",
            item.category_hint != "tagihan" && item.price && Decimal.to_string(item.price)
          )

        {:noreply, socket |> assign(:catalog, []) |> change(params, :validate)}
    end
  end

  def handle_event("price_update", _params, socket) do
    case Services.price_update(socket.assigns.catalog_account) do
      {:ok, rows} ->
        {:noreply, assign(socket, :price_rows, rows)}

      {:error, :unavailable} ->
        {:noreply, put_flash(socket, :error, "Harga SBI tidak bisa diambil. Coba lagi.")}
    end
  end

  def handle_event("apply_price_update", _params, socket) do
    {:ok, count} =
      Services.apply_price_update(socket.assigns.catalog_account, socket.assigns.price_rows || [])

    {:noreply,
     socket
     |> assign(:price_rows, nil)
     |> put_flash(:info, "#{count} produk diperbarui.")
     |> load_products()}
  end

  def handle_event("cancel_price_update", _params, socket),
    do: {:noreply, assign(socket, :price_rows, nil)}

  def handle_event("delete", %{"id" => id}, socket) do
    {:ok, product} = id |> Services.get_product!() |> Services.delete_product()

    {:noreply,
     socket |> put_flash(:info, "Produk layanan #{product.name} dihapus.") |> load_products()}
  end

  defp save(socket, params) do
    result =
      case socket.assigns.product do
        %Product{id: nil} -> Services.create_product(params)
        product -> Services.update_product(product, params)
      end

    case result do
      {:ok, product} ->
        {:noreply,
         socket
         |> put_flash(:info, "Produk layanan #{product.name} disimpan.")
         |> load_products()
         |> push_patch(to: ~p"/admin/services")}

      {:error, changeset} ->
        {:noreply,
         socket
         |> assign(form: to_form(changeset), unclear: %{})
         |> assign_preview(changeset)}
    end
  end

  # The amounts as typed ("10.150") → plain numbers, the margin by its kind; and
  # the fields that aren't clearly an amount, with their text and what is wrong.
  defp typed(params) do
    percent? = params["margin_type"] == "percent"

    Enum.reduce(~w(cost margin_value api_extra_fee)a, {params, %{}}, fn field,
                                                                        {params, unclear} ->
      key = to_string(field)

      case read_amount(params[key], percent? and field == :margin_value) do
        :none ->
          {params, unclear}

        {:ok, plain} ->
          {Map.put(params, key, plain), unclear}

        {:error, message} ->
          {Map.put(params, key, ""), Map.put(unclear, field, {params[key], message})}
      end
    end)
  end

  defp read_amount(nil, _percent?), do: :none
  defp read_amount(value, true), do: {:ok, AmountInput.typed(value, "percent")}
  defp read_amount(value, false), do: AmountInput.strict(value)

  defp change(socket, params, action \\ nil, unclear \\ %{}) do
    changeset = Services.change_product(socket.assigns.product, params)
    changeset = if action, do: Map.put(changeset, :action, action), else: changeset

    changeset =
      Enum.reduce(unclear, changeset, fn {field, {_typed, message}}, changeset ->
        Ecto.Changeset.add_error(
          %{changeset | errors: Keyword.delete(changeset.errors, field)},
          field,
          message
        )
      end)

    socket |> assign(form: to_form(changeset), unclear: unclear) |> assign_preview(changeset)
  end

  # What the field shows: text that isn't clearly an amount stays as typed.
  defp shown(form, unclear, field, kind \\ "amount") do
    case unclear do
      %{^field => {typed, _message}} -> typed
      _ -> AmountInput.show(form[field].value, kind)
    end
  end

  # The price as the form stands, when the numbers make one.
  defp assign_preview(socket, changeset) do
    product = Ecto.Changeset.apply_changes(changeset)

    preview =
      with true <- valid_numbers?(product),
           {:ok, %{price: price, cost: cost}} <-
             Services.price_for(product, if(Product.bill?(product), do: @sample_bill)) do
        %{bill?: Product.bill?(product), price: price, cost: cost}
      else
        _ -> nil
      end

    assign(socket, :preview, preview)
  end

  defp valid_numbers?(%Product{cost: %Decimal{}, margin_value: %Decimal{}}), do: true
  defp valid_numbers?(_product), do: false

  # A page past the end (the last product of the last page was just deleted)
  # falls back to the last one that exists.
  defp load_products(socket) do
    filters = [category: socket.assigns.category, operator: socket.assigns.operator]

    total = Services.count_products(filters)
    page = min(socket.assigns.page, max(1, ceil(total / @per_page)))

    products =
      Services.list_products(filters ++ [limit: @per_page, offset: (page - 1) * @per_page])

    assign(socket, products: products, total: total, page: page)
  end

  # The page buttons use JS.push, which sends the page as a JSON number.
  defp to_int(n) when is_integer(n), do: n
  defp to_int(n) when is_binary(n), do: String.to_integer(n)

  defp bill_form?(form), do: Ecto.Changeset.get_field(form.source, :category) == "tagihan"
  defp token_form?(form), do: Ecto.Changeset.get_field(form.source, :category) == "token_pln"

  defp brand_form?(form),
    do: Ecto.Changeset.get_field(form.source, :category) in ~w(pulsa paket_data)

  defp operator_filter?(category), do: category in ["", "pulsa", "paket_data"]

  defp category_label(%Product{category: category, operator: operator})
       when is_binary(operator),
       do: "#{category_label(category)} · #{Brand.label(operator)}"

  defp category_label(%Product{category: category}), do: category_label(category)

  defp category_label(category) do
    Enum.find_value(Services.categories(), category, fn {value, label} ->
      if value == category, do: label
    end)
  end

  defp put_if(params, _key, value) when value in [nil, false], do: params
  defp put_if(params, key, value), do: Map.put(params, key, value)

  defp vendor_status("gangguan"), do: "Gangguan"
  defp vendor_status("kosong"), do: "Kosong"
  defp vendor_status("tidak_ditemukan"), do: "Tidak ditemukan"
  defp vendor_status(_normal), do: nil

  defp vendor_price_up?(%Product{provider_price: %Decimal{} = price, cost: cost}),
    do: Decimal.gt?(price, cost)

  defp vendor_price_up?(_product), do: false

  defp margin_label(%Product{margin_type: "percent", margin_value: value}), do: "#{value}%"
  defp margin_label(%Product{margin_value: value}), do: format_money(value)

  defp price_label(product) do
    case Services.price_for(product, nil) do
      {:ok, %{price: price}} -> format_money(price)
      {:error, :bill_required} -> "Tagihan + #{margin_label(product)}"
    end
  end

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      Produk layanan
      <:subtitle>Pulsa, paket data, token PLN dan tagihan (khusus admin)</:subtitle>
      <:actions>
        <button :if={@catalog_account} type="button" phx-click="price_update" phx-disable-with="Mengambil harga..." class="chip">
          Perbarui dari SBI
        </button>
        <.link navigate={~p"/admin/services/commission"} class="chip">Komisi kasir</.link>
        <.link patch={~p"/admin/services/new"}><.button>Produk baru</.button></.link>
      </:actions>
    </.header>

    <section :if={@price_rows} id="price-update" class="mt-6 rounded-lg border border-gray-200 p-4">
      <h3 class="font-semibold">Perubahan dari SBI ({length(@price_rows)} produk)</h3>
      <p :if={@price_rows == []} class="mt-2 text-sm text-gray-500">SBI tidak menjawab untuk produk mana pun.</p>
      <div :for={row <- @price_rows} class="mt-2 flex flex-wrap justify-between gap-2 text-sm">
        <span class="font-medium">{row.product.name} <span class="text-gray-500">({row.product.provider_code})</span></span>
        <span>
          Modal {format_money(row.old_cost)} → {format_money(row.new_cost)}
          <span :if={row.new_price}>· harga {format_money(row.new_price)}</span>
          <span :if={vendor_status(row.status)} class="ml-1 rounded-full bg-amber-100 px-2 text-xs text-amber-800">
            {vendor_status(row.status)}
          </span>
        </span>
      </div>
      <div class="mt-4 flex gap-2">
        <.button phx-click="apply_price_update">Simpan perubahan</.button>
        <button type="button" phx-click="cancel_price_update" class="chip">Batal</button>
      </div>
    </section>

    <form phx-change="filter" class="mt-6 flex flex-wrap gap-2">
      <select name="category" class="form-control max-w-xs" aria-label="Kategori">
        <option value="" selected={@category == ""}>Semua kategori</option>
        <option :for={{value, label} <- Services.categories()} value={value} selected={@category == value}>
          {label}
        </option>
      </select>
      <select :if={operator_filter?(@category)} name="operator" class="form-control max-w-xs" aria-label="Operator">
        <option value="" selected={@operator == ""}>Semua operator</option>
        <option :for={{label, key} <- Brand.options()} value={key} selected={@operator == key}>
          {label}
        </option>
        <option value="other" selected={@operator == "other"}>Lainnya (tanpa operator)</option>
      </select>
      <%!-- A plain download (not a LiveView event): the file holds what the filters show. --%>
      <a
        href={~p"/admin/services/export.xlsx?#{[category: @category, operator: @operator]}"}
        class="btn btn-sm self-center"
        download
      >
        Export Excel
      </a>
    </form>

    <%!-- Below landscape-tablet width a row doesn't fit: one card per product, its actions in reach. --%>
    <div class="mt-4 space-y-2 lg:hidden">
      <div :for={product <- @products} id={"service-product-card-#{product.id}"} class="list-card flex-wrap">
        <span class="min-w-0 flex-1">
          <span class="block font-medium">{product.name}</span>
          <span class="block text-xs text-gray-500">
            {category_label(product)}
            · <span class="whitespace-nowrap">Modal {format_money(product.cost)}</span>
            · <span class="whitespace-nowrap">Margin {margin_label(product)}</span>
          </span>
        </span>
        <span class="text-right font-semibold">{price_label(product)}</span>
        <span class="w-full"><.product_status product={product} /></span>
        <span class="flex w-full flex-wrap gap-2">
          <.link patch={~p"/admin/services/#{product}/edit"} class="chip">Edit</.link>
          <.link
            phx-click={JS.push("delete", value: %{id: product.id})}
            data-confirm="Hapus produk layanan ini? Transaksi lamanya tetap tersimpan."
            class="chip"
          >
            Hapus
          </.link>
        </span>
      </div>
      <p :if={@products == []} class="text-sm text-gray-500">Tidak ada produk.</p>
    </div>

    <div class="hidden lg:block">
    <.table id="service-products" rows={@products}>
      <:col :let={product} label="Nama">{product.name}</:col>
      <:col :let={product} label="Kategori">{category_label(product)}</:col>
      <:col :let={product} label="Modal">{format_money(product.cost)}</:col>
      <:col :let={product} label="Margin">{margin_label(product)}</:col>
      <:col :let={product} label="Harga">{price_label(product)}</:col>
      <:col :let={product} label="Status"><.product_status product={product} /></:col>
      <:action :let={product}>
        <.link patch={~p"/admin/services/#{product}/edit"}>Edit</.link>
      </:action>
      <:action :let={product}>
        <.link
          phx-click={JS.push("delete", value: %{id: product.id})}
          data-confirm="Hapus produk layanan ini? Transaksi lamanya tetap tersimpan."
        >
          Hapus
        </.link>
      </:action>
    </.table>
    </div>
    <.pagination page={@page} per_page={@per_page} total={@total} noun="produk" />

    <.modal :if={@form} id="service-product-modal" show on_cancel={JS.patch(~p"/admin/services")}>
      <h3 class="text-lg font-semibold">{if @product.id, do: "Ubah produk layanan", else: "Produk layanan baru"}</h3>

      <form :if={@catalog_account} phx-change="search_catalog" phx-submit="search_catalog" class="mt-4">
        <label class="block text-sm">
          Cari di daftar SBI
          <input type="search" name="q" phx-debounce="400" placeholder="mis. telkomsel 10, pln 20" class="form-control" autocomplete="off" />
        </label>
      </form>
      <div :if={@catalog != []} id="catalog-results" class="mt-2 max-h-60 overflow-y-auto rounded border border-gray-200">
        <button
          :for={item <- @catalog}
          type="button"
          phx-click={JS.push("pick_catalog", value: %{code: item.code})}
          class="flex w-full justify-between gap-2 border-b border-gray-100 px-3 py-2 text-left text-sm hover:bg-gray-50"
        >
          <span><span class="font-medium">{item.code}</span> · {item.name}</span>
          <span class="text-right text-gray-600">
            <span :if={item.price}>{format_money(item.price)}</span>
            <span :if={item.admin}>Admin {format_money(item.admin)} · Komisi {format_money(item.commission || Decimal.new(0))}</span>
            <span :if={vendor_status(item.status)} class="ml-1 text-amber-700">{vendor_status(item.status)}</span>
          </span>
        </button>
      </div>

      <.form for={@form} id="service-product-form" phx-change="validate" phx-submit="save" class="mt-4 space-y-1">
        <.input field={@form[:name]} type="text" label="Nama (mis. Pulsa Telkomsel 10.000)" required />
        <.input field={@form[:category]} type="select" label="Kategori" options={Enum.map(Services.categories(), fn {v, l} -> {l, v} end)} />
        <.input
          :if={brand_form?(@form)}
          field={@form[:operator]}
          type="select"
          label="Operator"
          prompt="Lainnya"
          options={Brand.options()}
        />
        <.input field={@form[:provider_code]} type="text" label="Kode produk vendor (untuk akun API)" maxlength="60" />
        <div :if={token_form?(@form)}>
          <.input field={@form[:owner_check]} type="checkbox" label="Cek pelanggan dulu (akun API)" />
          <p class="-mt-1 text-xs text-gray-500">
            Bila tidak dicentang, token dibeli langsung seperti pulsa, tanpa cek nama pemilik meter.
          </p>
          <.input
            field={@form[:provider_check_code]}
            type="text"
            label="Kode cek pelanggan (akun API)"
            placeholder="CPLNPRA"
            maxlength="60"
          />
          <p class="-mt-1 text-xs text-gray-500">
            Dipakai untuk Cek pelanggan sebelum token dibeli. Kosongkan untuk memakai kode bawaan penyedia (SBI: CPLNPRA).
          </p>
        </div>
        <.input
          field={@form[:cost]}
          type="text"
          inputmode="decimal"
          value={shown(@form, @unclear, :cost)}
          label={if bill_form?(@form), do: "Biaya penyedia (Rp, di atas tagihan)", else: "Modal (Rp, yang dipotong penyedia)"}
        />
        <.input field={@form[:margin_type]} type="select" label="Jenis margin" options={[{"Rupiah", "amount"}, {"Persen", "percent"}]} />
        <.input
          field={@form[:margin_value]}
          type="text"
          inputmode="decimal"
          value={shown(@form, @unclear, :margin_value, to_string(@form[:margin_type].value))}
          label={if bill_form?(@form), do: "Biaya admin ke pelanggan", else: "Margin"}
        />
        <.input
          :if={bill_form?(@form)}
          field={@form[:api_extra_fee]}
          type="text"
          inputmode="decimal"
          value={shown(@form, @unclear, :api_extra_fee)}
          label="Biaya tambahan toko (akun API), per bulan di atas total penyedia"
        />
        <div :if={bill_form?(@form)}>
          <.input field={@form[:ask_months]} type="checkbox" label="Tanyakan jumlah bulan saat cek tagihan" />
          <p class="-mt-1 text-xs text-gray-500">
            Untuk tagihan yang bisa dibayar beberapa bulan sekaligus (mis. BPJS). Hanya berlaku di akun API.
          </p>
        </div>
        <.input
          field={@form[:price_rounding]}
          type="select"
          label="Pembulatan harga"
          options={[{"Tidak dibulatkan", 0}, {"Ke atas 100", 100}, {"Ke atas 500", 500}, {"Ke atas 1.000", 1000}]}
        />
        <p class="-mt-1 text-xs text-gray-500">
          Harga ke pelanggan dibulatkan ke atas (mis. 11.659 → 11.700 dengan 100). Modal tidak berubah; selisihnya masuk margin.
        </p>
        <.input field={@form[:active]} type="checkbox" label="Aktif (bisa dijual)" />

        <p :if={@preview && not @preview.bill?} class="mt-3 rounded bg-gray-50 p-3 text-sm">
          Harga jual: <strong>{format_money(@preview.price)}</strong>
        </p>
        <p :if={@preview && @preview.bill?} class="mt-3 rounded bg-gray-50 p-3 text-sm">
          Contoh tagihan Rp 100.000: harga <strong>{format_money(@preview.price)}</strong>,
          modal {format_money(@preview.cost)}
        </p>

        <div class="mt-6"><.button class="w-full">Simpan</.button></div>
      </.form>
    </.modal>
    """
  end

  defp product_status(assigns) do
    ~H"""
    <span class={if @product.active, do: "text-green-600", else: "text-gray-400"}>
      {if @product.active, do: "Aktif", else: "Nonaktif"}
    </span>
    <span :if={vendor_status(@product.provider_status)} class="ml-1 rounded-full bg-amber-100 px-2 text-xs text-amber-800">
      {vendor_status(@product.provider_status)}
    </span>
    <span :if={vendor_price_up?(@product)} class="ml-1 rounded-full bg-red-100 px-2 text-xs text-red-700">
      Modal SBI naik
    </span>
    """
  end
end
