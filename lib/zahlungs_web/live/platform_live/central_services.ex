defmodule ZahlungsWeb.PlatformLive.CentralServices do
  @moduledoc """
  The platform operator's "Layanan pusat" (`Zahlungs.CentralServices`): the
  products organizations on central services sell, with their cost and harga usaha.

  The form is a popup of this page. It keeps what was typed (`@values`) apart
  from what the context reads, so an amount that can't be read stays on screen.
  """
  use ZahlungsWeb, :live_view

  alias Ecto.Changeset
  alias Zahlungs.{CentralServices, Services}
  alias Zahlungs.CentralServices.Product
  alias Zahlungs.Services.{Brand, CentralDesk}
  alias ZahlungsWeb.AmountInput

  @per_page 25

  # What the preview of a bill's price is worked out for.
  @sample_total Decimal.new(100_000)

  @impl true
  def mount(_params, _session, socket) do
    {:ok, account} = CentralServices.get_account(socket.assigns.current_user)
    {:ok, waiting} = CentralDesk.count_attention(socket.assigns.current_user)

    {:ok,
     socket
     |> assign(page_title: "Layanan pusat", account?: account != nil, waiting: waiting)
     |> assign(category: "", search: "", page: 1, per_page: @per_page)
     |> assign(price_update: nil, asking_prices?: false)
     |> assign(default_margin: CentralServices.default_margin(), default_popup: nil)
     |> load()}
  end

  @impl true
  def handle_params(params, _url, socket),
    do: {:noreply, open(socket, socket.assigns.live_action, params)}

  defp open(socket, :index, _params), do: close(socket)
  defp open(socket, :new, _params), do: open_form(socket, %Product{category: "pulsa"})

  defp open(socket, :edit, %{"id" => id}) do
    case CentralServices.get_product(socket.assigns.current_user, id) do
      {:ok, product} ->
        open_form(socket, product)

      {:error, _reason} ->
        socket
        |> close()
        |> put_flash(:error, "Produk tidak ditemukan.")
        |> push_patch(to: ~p"/platform/services")
    end
  end

  defp close(socket),
    do: socket |> assign(product: nil, values: %{}, errors: [], preview: nil) |> clear_catalog()

  defp clear_catalog(socket), do: assign(socket, catalog: [], catalog_error: nil)

  defp open_form(socket, product) do
    socket |> assign(:product, product) |> clear_catalog() |> typed(values(product), false)
  end

  # The form's fields for a product, as a person would type them.
  defp values(product) do
    %{
      "name" => product.name,
      "category" => product.category,
      "operator" => product.operator,
      "provider_code" => product.provider_code,
      "provider_check_code" => product.provider_check_code,
      "owner_check" => to_string(product.owner_check),
      "ask_months" => to_string(product.ask_months),
      "cost" => if(product.id, do: AmountInput.show(product.cost), else: ""),
      "margin_type" => product.margin_type,
      "margin_value" =>
        if(product.id, do: AmountInput.show(product.margin_value, product.margin_type), else: ""),
      "price_rounding" => to_string(product.price_rounding),
      "active" => to_string(product.active)
    }
  end

  @impl true
  def handle_event("filter", params, socket) do
    {:noreply,
     socket
     |> assign(category: params["category"] || "", search: params["search"] || "", page: 1)
     |> load()}
  end

  def handle_event("page", %{"to" => to}, socket),
    do: {:noreply, socket |> assign(:page, max(1, to_int(to))) |> load()}

  def handle_event("change", %{"product" => params}, socket) do
    before = socket.assigns.values
    values = Map.merge(before, params)

    # A margin typed as rupiah means something else as a percent or a bill's fee.
    values =
      if margin_kind(values) == margin_kind(before),
        do: values,
        else: Map.put(values, "margin_value", "")

    {:noreply, typed(socket, values, false)}
  end

  def handle_event("save", %{"product" => params}, socket) do
    socket = typed(socket, Map.merge(socket.assigns.values, params), true)
    if socket.assigns.errors == [], do: {:noreply, save(socket)}, else: {:noreply, socket}
  end

  def handle_event("search_catalog", %{"q" => query}, socket) do
    # SBI isn't asked for nothing.
    if String.trim(query) == "",
      do: {:noreply, clear_catalog(socket)},
      else: {:noreply, search_catalog(socket, query)}
  end

  # Fills the form from SBI's list; everything can still be changed.
  def handle_event("pick_catalog", %{"code" => code}, socket) do
    case Enum.find(socket.assigns.catalog, &(&1.code == code)) do
      nil ->
        {:noreply, socket}

      item ->
        values = Map.merge(socket.assigns.values, catalog_values(item))
        {:noreply, socket |> clear_catalog() |> typed(values, false)}
    end
  end

  def handle_event("price_update", _params, %{assigns: %{asking_prices?: true}} = socket),
    do: {:noreply, socket}

  # SBI is asked product by product, which can outlast the browser's wait for
  # an event (30 seconds, then it reloads the page).
  def handle_event("price_update", _params, socket) do
    operator = socket.assigns.current_user

    {:noreply,
     socket
     |> clear_flash()
     |> assign(price_update: nil, asking_prices?: true)
     |> start_async(:price_update, fn -> CentralServices.price_update(operator) end)}
  end

  def handle_event("cancel_price_update", _params, socket),
    do: {:noreply, assign(socket, :price_update, nil)}

  def handle_event("apply_price_update", _params, %{assigns: %{price_update: nil}} = socket),
    do: {:noreply, socket}

  def handle_event("apply_price_update", _params, socket) do
    %{current_user: operator, price_update: %{rows: rows}} = socket.assigns
    {:ok, count} = CentralServices.apply_price_update(operator, rows)

    {:noreply,
     socket
     |> assign(:price_update, nil)
     |> put_flash(:info, "#{count} produk diperbarui.")
     |> load()}
  end

  ## The default margin: typed, then reviewed, as it changes prices everywhere

  def handle_event("open_default", _params, %{assigns: %{account?: false}} = socket),
    do: {:noreply, socket}

  def handle_event("open_default", _params, socket) do
    default = CentralServices.default_margin()

    {:noreply,
     assign(socket,
       default_margin: default,
       default_popup: %{step: :form, typed: AmountInput.show_whole(default), error: nil}
     )}
  end

  def handle_event("cancel_default", _params, socket),
    do: {:noreply, assign(socket, :default_popup, nil)}

  def handle_event(
        "review_default",
        %{"default" => %{"amount" => typed}},
        %{assigns: %{default_popup: %{step: :form}}} = socket
      ) do
    {:noreply, assign(socket, :default_popup, review_default(socket, typed))}
  end

  # What was reviewed is what is saved, not what the browser sends now.
  def handle_event(
        "save_default",
        _params,
        %{assigns: %{default_popup: %{step: :review, amount: amount}}} = socket
      ) do
    {:ok, account} = CentralServices.set_default_margin(socket.assigns.current_user, amount)

    {:noreply,
     socket
     |> assign(default_margin: account.default_margin, default_popup: nil)
     |> put_flash(:info, "Untung bawaan usaha disimpan.")}
  end

  # A second click, or an event of a popup that has just closed.
  def handle_event(event, _params, socket) when event in ["review_default", "save_default"],
    do: {:noreply, socket}

  def handle_event("delete", %{"id" => id}, socket) do
    operator = socket.assigns.current_user

    socket =
      with {:ok, product} <- CentralServices.get_product(operator, id),
           {:ok, _} <- CentralServices.delete_product(operator, product) do
        put_flash(socket, :info, "#{product.name} dihapus.")
      else
        {:error, :in_use} ->
          put_flash(socket, :error, "Produk ini sudah dipakai usaha. Nonaktifkan saja.")

        _ ->
          put_flash(socket, :error, "Produk tidak ditemukan.")
      end

    {:noreply, load(socket)}
  end

  @impl true
  def handle_async(:price_update, result, socket) do
    socket = assign(socket, :asking_prices?, false)

    {:noreply,
     case result do
       {:ok, {:ok, %{rows: [], unanswered: 0}}} ->
         put_flash(socket, :info, "Tidak ada perubahan harga.")

       {:ok, {:ok, update}} ->
         assign(socket, :price_update, update)

       {:ok, {:error, :no_account}} ->
         put_flash(socket, :error, "Isi akun SBI dulu.")

       _error_or_exit ->
         put_flash(socket, :error, "Harga SBI tidak bisa diambil. Coba lagi.")
     end}
  end

  defp review_default(socket, typed) do
    with {:ok, plain} <- AmountInput.strict(typed),
         %Changeset{valid?: true} = changeset <- CentralServices.change_default_margin(plain) do
      {:ok, organizations} = CentralServices.count_organizations(socket.assigns.current_user)
      amount = Changeset.apply_changes(changeset).default_margin
      %{step: :review, amount: amount, organizations: organizations}
    else
      {:error, message} ->
        %{step: :form, typed: typed, error: message}

      %Changeset{errors: [{_field, {message, _}} | _]} ->
        %{step: :form, typed: typed, error: message}
    end
  end

  defp default_label(nil), do: "belum diisi"
  defp default_label(amount), do: format_price(amount)

  defp margin_kind(%{"category" => "tagihan"}), do: "bill"
  defp margin_kind(values), do: values["margin_type"]

  defp search_catalog(socket, query) do
    case CentralServices.search_catalog(socket.assigns.current_user, query) do
      {:ok, items} ->
        message = if items == [], do: "Tidak ada di daftar harga SBI."
        assign(socket, catalog: items, catalog_error: message)

      {:error, _reason} ->
        assign(socket, catalog: [], catalog_error: "Daftar harga SBI tidak bisa diambil.")
    end
  end

  defp catalog_values(item) do
    cost = if item.category_hint == "tagihan", do: item.admin, else: item.price

    # What SBI doesn't say is left blank, not as the item picked before had it.
    values = %{
      "name" => item.name,
      "provider_code" => item.code,
      "operator" => item.brand,
      "cost" => AmountInput.show(cost)
    }

    if item.category_hint, do: Map.put(values, "category", item.category_hint), else: values
  end

  defp save(socket) do
    %{product: product, current_user: operator} = socket.assigns
    {attrs, []} = attrs(socket.assigns.values)

    result =
      if product.id,
        do: CentralServices.update_product(operator, product, attrs),
        else: CentralServices.create_product(operator, attrs)

    case result do
      {:ok, saved} ->
        socket
        |> put_flash(:info, "#{saved.name} disimpan.")
        |> load()
        |> push_patch(to: ~p"/platform/services")

      {:error, %Changeset{errors: errors}} ->
        assign(socket, :errors, errors)

      {:error, _reason} ->
        put_flash(socket, :error, "Produk tidak bisa disimpan.")
    end
  end

  # Takes what is in the form: the price it makes and, when saving, what is
  # wrong with it.
  defp typed(socket, values, show_errors?) do
    {attrs, unread} = attrs(values)
    changeset = CentralServices.change_product(socket.assigns.product, attrs)
    errors = unread ++ Keyword.drop(changeset.errors, Keyword.keys(unread))

    assign(socket,
      values: values,
      errors: if(show_errors?, do: errors, else: []),
      preview: preview(Changeset.apply_changes(changeset), Keyword.take(errors, price_fields()))
    )
  end

  defp price_fields, do: [:cost, :margin_type, :margin_value, :price_rounding, :category]

  # The amounts as plain numbers, and the errors of those that can't be read.
  defp attrs(%{"category" => "tagihan"} = values),
    do: read_amounts(%{values | "margin_type" => "amount"})

  defp attrs(values), do: read_amounts(values)

  defp read_amounts(values) do
    Enum.reduce([:cost, :margin_value], {values, []}, fn field, {attrs, errors} ->
      key = to_string(field)

      case read_amount(field, values[key] || "", values["margin_type"]) do
        {:ok, amount} -> {Map.put(attrs, key, amount), errors}
        {:error, message} -> {attrs, [{field, {message, []}} | errors]}
      end
    end)
  end

  defp read_amount(:margin_value, value, "percent"),
    do: {:ok, AmountInput.typed(value, "percent")}

  defp read_amount(_field, value, _margin_type), do: AmountInput.strict(value)

  defp preview(_product, [_ | _]), do: nil

  defp preview(product, []) do
    if Product.bill?(product),
      do: {:bill, CentralServices.business_bill_price(product, @sample_total, 1)},
      else: {:price, CentralServices.business_price(product)}
  end

  # A page past the end falls back to the last one there is.
  defp load(socket) do
    %{current_user: operator, category: category, search: search} = socket.assigns
    filters = [category: category, search: search]
    {:ok, total} = CentralServices.count_products(operator, filters)
    page = min(socket.assigns.page, max(1, ceil(total / @per_page)))

    {:ok, products} =
      CentralServices.list_products(
        operator,
        filters ++ [limit: @per_page, offset: (page - 1) * @per_page]
      )

    assign(socket, products: products, total: total, page: page)
  end

  # Page buttons send the page as a JSON number.
  defp to_int(n) when is_integer(n), do: n
  defp to_int(n) when is_binary(n), do: String.to_integer(n)

  defp category_options, do: for({value, label} <- Services.categories(), do: {label, value})

  defp category_label(%Product{category: category, operator: operator}) do
    label =
      Enum.find_value(Services.categories(), category, fn {value, label} ->
        if value == category, do: label
      end)

    if operator, do: "#{label} · #{Brand.label(operator)}", else: label
  end

  defp vendor_status("gangguan"), do: "Gangguan di SBI"
  defp vendor_status("kosong"), do: "Kosong di SBI"
  defp vendor_status("tidak_ditemukan"), do: "Tidak ditemukan di SBI"
  defp vendor_status(_normal), do: nil

  defp profit(product),
    do: Decimal.sub(CentralServices.business_price(product), product.cost)

  defp cost_label("tagihan"), do: "Admin SBI per bulan (keterangan)"
  defp cost_label(_category), do: "Modal (yang dipotong SBI)"

  @impl true
  def render(assigns) do
    ~H"""
    <div class="md3 -m-6 rounded-xl bg-surface p-4 text-on-surface sm:p-6">
      <div class="flex flex-wrap items-start justify-between gap-3">
        <div>
          <h1 class="text-title-lg">Layanan pusat</h1>
          <p class="mt-1 max-w-xl text-body-md text-on-surface-variant">
            Dijual oleh usaha yang memakai layanan pusat, dan memotong Saldo usahanya. Usaha lain menjual lewat akun depositnya sendiri.
          </p>
        </div>
        <div class="flex flex-wrap gap-2">
          <.md_button
            variant={if @waiting > 0, do: "filled", else: "outlined"}
            navigate={~p"/platform/services/transactions"}
          >
            Transaksi{if @waiting > 0, do: " (#{@waiting})"}
          </.md_button>
          <.md_button variant="outlined" navigate={~p"/platform/services/profit"}>
            Laporan untung
          </.md_button>
          <.md_button variant="outlined" navigate={~p"/platform/services/account"}>
            Akun SBI
          </.md_button>
        </div>
      </div>
      <p :if={not @account?} class="mt-2 text-body-md text-on-surface-variant">
        Akun SBI belum diisi.
      </p>

      <div class="mt-4 flex flex-wrap gap-2">
        <.md_button type="button" phx-click={JS.patch(~p"/platform/services/new")}>
          Produk baru
        </.md_button>
        <.md_button
          variant="tonal"
          type="button"
          phx-click="price_update"
          disabled={@asking_prices?}
        >
          Perbarui harga
        </.md_button>
        <.md_button variant="outlined" navigate={~p"/platform/services/copy"}>
          Salin dari usaha
        </.md_button>
      </div>

      <div :if={@account?} class="mt-3 text-body-md">
        <p id="default-margin">
          Untung bawaan usaha: <span class="tabular-nums">{default_label(@default_margin)}</span>
          <.md_button variant="text" type="button" phx-click="open_default">Ubah</.md_button>
        </p>
        <p class="text-on-surface-variant">
          Untuk produk yang belum diatur admin usaha. Tagihan: per bulan.
        </p>
      </div>
      <.default_dialog :if={@default_popup} popup={@default_popup} now={@default_margin} />

      <p :if={@asking_prices?} role="status" class="mt-3 text-body-md text-on-surface-variant">
        Mengambil harga dari SBI. Bisa sampai beberapa menit.
      </p>
      <section
        :if={@price_update}
        id="price-update"
        class="mt-4 rounded-md3-lg bg-surface-container-high p-4"
      >
        <h2 class="text-title-md">Perubahan dari SBI ({length(@price_update.rows)} produk)</h2>
        <p :if={@price_update.unanswered > 0} class="mt-1 text-body-md text-on-surface-variant">
          SBI tidak menjawab untuk {@price_update.unanswered} produk. Produk itu tidak berubah.
        </p>
        <ul class="mt-2 divide-y divide-outline-variant">
          <li :for={row <- @price_update.rows} class="py-2">
            <p class="break-words text-title-sm">{row.product.name}</p>
            <p class="text-body-md tabular-nums">
              <span :if={not Decimal.equal?(row.new_cost, row.product.cost)}>
                <span class="whitespace-nowrap">Modal {format_price(row.product.cost)} → {format_price(row.new_cost)}</span>
                · <span class="whitespace-nowrap">Harga usaha {format_price(row.old_price)} → {format_price(row.new_price)}</span>
              </span>
              <span :if={row.status != (row.product.provider_status || "normal")}>
                {vendor_status(row.status) || "Tersedia lagi di SBI"}
              </span>
            </p>
          </li>
        </ul>
        <p :if={@price_update.rows != []} class="mt-2 text-body-md text-on-surface-variant">
          Modal baru juga mengubah harga jual usaha yang memakai akunnya sendiri.
        </p>
        <div class="mt-3 flex flex-wrap gap-2">
          <.md_button
            :if={@price_update.rows != []}
            type="button"
            phx-click="apply_price_update"
            phx-disable-with="Menyimpan..."
          >
            Simpan perubahan
          </.md_button>
          <.md_button variant="text" type="button" phx-click="cancel_price_update">
            {if @price_update.rows == [], do: "Tutup", else: "Batal"}
          </.md_button>
        </div>
      </section>

      <form
        id="central-filter"
        phx-change="filter"
        phx-submit="filter"
        class="mt-4 flex max-w-2xl flex-wrap items-end gap-3"
      >
        <.md_search
          id="central-search"
          name="search"
          value={@search}
          placeholder="Cari nama atau kode..."
          aria-label="Cari nama atau kode"
          autocomplete="off"
          phx-debounce="300"
          class="min-w-[14rem] flex-1"
        />
        <.md_text_field
          id="central-category"
          type="select"
          name="category"
          label="Kategori"
          prompt="Semua kategori"
          options={category_options()}
          value={@category}
        />
      </form>

      <p :if={@products == []} class="mt-6 text-body-md text-on-surface-variant">
        {if @category == "" and String.trim(@search) == "",
          do: "Belum ada produk.",
          else: "Tidak ada produk yang cocok."}
      </p>
      <ul
        :if={@products != []}
        id="central-products"
        class="mt-4 divide-y divide-outline-variant rounded-md3-lg bg-surface-container-lowest"
      >
        <li :for={product <- @products} id={"product-#{product.id}"} class="px-4 py-3">
          <div class="flex flex-wrap items-start justify-between gap-x-4 gap-y-1">
            <div class="min-w-0 flex-1 basis-56">
              <p class="break-words text-title-sm">{product.name}</p>
              <p class="break-words text-body-sm text-on-surface-variant">
                {category_label(product)} · {product.provider_code}
              </p>
            </div>
            <div :if={not Product.bill?(product)} class="text-right tabular-nums">
              <p class="text-title-sm">{format_price(CentralServices.business_price(product))}</p>
              <p class="text-body-sm text-on-surface-variant">
                <span class="whitespace-nowrap">Modal {format_price(product.cost)}</span>
                · <span class="whitespace-nowrap">Untung {format_price(profit(product))}</span>
              </p>
            </div>
            <div :if={Product.bill?(product)} class="text-right tabular-nums">
              <p class="text-title-sm">Biaya pengelola {format_price(product.margin_value)}/bulan</p>
              <p class="text-body-sm text-on-surface-variant">
                Admin SBI {format_price(product.cost)}/bulan
              </p>
            </div>
          </div>
          <div class="mt-1 flex flex-wrap items-center gap-2">
            <.md_badge tone={if product.active, do: "success", else: "neutral"}>
              {if product.active, do: "Aktif", else: "Nonaktif"}
            </.md_badge>
            <.md_badge :if={vendor_status(product.provider_status)} tone="warning">
              {vendor_status(product.provider_status)}
            </.md_badge>
            <span class="flex-1"></span>
            <.md_button
              variant="text"
              type="button"
              phx-click={JS.patch(~p"/platform/services/#{product.id}/edit")}
            >
              Ubah
            </.md_button>
            <.md_button
              variant="text"
              type="button"
              phx-click="delete"
              phx-value-id={product.id}
              data-confirm={"Hapus #{product.name}?"}
            >
              Hapus
            </.md_button>
          </div>
        </li>
      </ul>
      <.pagination page={@page} per_page={@per_page} total={@total} noun="produk" />

      <.md_dialog
        :if={@product}
        id="central-product-dialog"
        show
        on_cancel={JS.patch(~p"/platform/services")}
      >
        <:title>{if @product.id, do: "Ubah produk", else: "Produk baru"}</:title>

        <form
          id="central-catalog"
          phx-change="search_catalog"
          phx-submit="search_catalog"
          class="mt-4"
        >
          <.md_text_field
            id="central-catalog-q"
            type="search"
            name="q"
            label="Cari di daftar harga SBI"
            placeholder="mis. telkomsel 10"
            autocomplete="off"
            phx-debounce="400"
          />
        </form>
        <p :if={@catalog_error} role="status" class="mt-2 text-body-sm text-on-surface-variant">
          {@catalog_error}
        </p>
        <ul
          :if={@catalog != []}
          id="catalog-results"
          class="mt-2 max-h-60 divide-y divide-outline-variant overflow-y-auto rounded-md3-md bg-surface-container-lowest"
        >
          <li :for={item <- @catalog}>
            <button
              type="button"
              phx-click="pick_catalog"
              phx-value-code={item.code}
              class="md-state flex min-h-[44px] w-full justify-between gap-3 px-3 py-2 text-left text-body-md"
            >
              <span class="min-w-0 break-words">{item.name} · {item.code}</span>
              <span class="shrink-0 text-right tabular-nums">
                <span :if={item.price}>{format_price(item.price)}</span>
                <span :if={item.admin}>Admin {format_price(item.admin)}</span>
                <span :if={vendor_status(item.status)} class="block text-body-sm text-error">
                  {vendor_status(item.status)}
                </span>
              </span>
            </button>
          </li>
        </ul>

        <form
          id="central-product-form"
          phx-change="change"
          phx-submit="save"
          class="mt-4 space-y-3"
        >
          <.md_text_field
            id="product-name"
            name="product[name]"
            value={@values["name"]}
            label="Nama"
            maxlength="160"
            autocomplete="off"
            errors={translate_errors(@errors, :name)}
          />
          <.md_text_field
            id="product-category"
            type="select"
            name="product[category]"
            value={@values["category"]}
            label="Kategori"
            options={category_options()}
            errors={translate_errors(@errors, :category)}
          />
          <.md_text_field
            :if={@values["category"] in ~w(pulsa paket_data)}
            id="product-operator"
            type="select"
            name="product[operator]"
            value={@values["operator"]}
            label="Operator"
            prompt="Lainnya"
            options={Brand.options()}
            errors={translate_errors(@errors, :operator)}
          />
          <.md_text_field
            id="product-code"
            name="product[provider_code]"
            value={@values["provider_code"]}
            label="Kode SBI"
            maxlength="60"
            autocomplete="off"
            errors={translate_errors(@errors, :provider_code)}
          />
          <div :if={@values["category"] == "token_pln"} class="space-y-3">
            <.check
              name="owner_check"
              value={@values["owner_check"]}
              label="Cek pelanggan dulu sebelum token dibeli"
            />
            <.md_text_field
              id="product-check-code"
              name="product[provider_check_code]"
              value={@values["provider_check_code"]}
              label="Kode cek pelanggan"
              supporting="Kosongkan untuk memakai kode bawaan SBI (CPLNPRA)."
              maxlength="60"
              autocomplete="off"
              errors={translate_errors(@errors, :provider_check_code)}
            />
          </div>
          <.md_text_field
            id="product-cost"
            name="product[cost]"
            value={@values["cost"]}
            label={cost_label(@values["category"])}
            inputmode="decimal"
            autocomplete="off"
            phx-hook="MoneyInput"
            data-strict
            errors={translate_errors(@errors, :cost)}
          />
          <.md_text_field
            :if={@values["category"] != "tagihan"}
            id="product-margin-type"
            type="select"
            name="product[margin_type]"
            value={@values["margin_type"]}
            label="Jenis untung"
            options={[{"Rupiah", "amount"}, {"Persen dari modal", "percent"}]}
            errors={translate_errors(@errors, :margin_type)}
          />
          <%!-- Two fields, so the rupiah one's hook never touches a percent. --%>
          <.md_text_field
            :if={@values["category"] == "tagihan" or @values["margin_type"] != "percent"}
            id="product-margin-amount"
            name="product[margin_value]"
            value={@values["margin_value"]}
            label={if @values["category"] == "tagihan", do: "Biaya pengelola per bulan", else: "Untung"}
            inputmode="decimal"
            autocomplete="off"
            phx-hook="MoneyInput"
            data-strict
            errors={translate_errors(@errors, :margin_value)}
          />
          <.md_text_field
            :if={@values["category"] != "tagihan" and @values["margin_type"] == "percent"}
            id="product-margin-percent"
            name="product[margin_value]"
            value={@values["margin_value"]}
            label="Untung (%)"
            inputmode="decimal"
            autocomplete="off"
            errors={translate_errors(@errors, :margin_value)}
          />
          <.check
            :if={@values["category"] == "tagihan"}
            name="ask_months"
            value={@values["ask_months"]}
            label="Tanyakan jumlah bulan saat cek tagihan"
          />
          <.md_text_field
            id="product-rounding"
            type="select"
            name="product[price_rounding]"
            value={@values["price_rounding"]}
            label="Pembulatan harga usaha"
            options={rounding_options()}
            errors={translate_errors(@errors, :price_rounding)}
          />
          <.check name="active" value={@values["active"]} label="Aktif" />
          <p class="text-body-sm text-on-surface-variant">
            Berlaku langsung di semua usaha. Kalau tidak aktif, produk ini berhenti dijual.
          </p>

          <p
            :if={@preview}
            id="price-preview"
            class="rounded-md3-md bg-surface-container-highest px-4 py-2 text-body-md"
          >
            {preview_text(@preview)}
          </p>

          <div class="flex flex-wrap justify-end gap-2">
            <.md_button variant="text" type="button" phx-click={JS.patch(~p"/platform/services")}>
              Batal
            </.md_button>
            <.md_button type="submit" phx-disable-with="Menyimpan...">Simpan</.md_button>
          </div>
        </form>
      </.md_dialog>
    </div>
    """
  end

  @doc "The choices for rounding harga usaha; also for the copy page."
  def rounding_options,
    do: [
      {"Tidak dibulatkan", "0"},
      {"Ke atas 100", "100"},
      {"Ke atas 500", "500"},
      {"Ke atas 1.000", "1000"}
    ]

  defp preview_text({:price, price}), do: "Harga usaha: #{format_price(price)}"

  defp preview_text({:bill, price}),
    do:
      "Contoh: total dari SBI #{format_price(@sample_total)} untuk 1 bulan, " <>
        "harga usaha #{format_price(price)}"

  attr :name, :string, required: true
  attr :value, :string, default: nil
  attr :label, :string, required: true

  defp check(assigns) do
    ~H"""
    <label class="flex min-h-[44px] items-center gap-3 text-body-md">
      <input type="hidden" name={"product[#{@name}]"} value="false" />
      <input
        type="checkbox"
        id={"product-#{@name}"}
        name={"product[#{@name}]"}
        value="true"
        checked={@value == "true"}
        class="form-checkbox"
      />
      {@label}
    </label>
    """
  end

  attr :popup, :map, required: true
  attr :now, :any, required: true

  defp default_dialog(%{popup: %{step: :form}} = assigns) do
    ~H"""
    <.md_dialog id="default-form-dialog" show on_cancel={JS.push("cancel_default")}>
      <:title>Untung bawaan usaha</:title>
      <form id="default-form" phx-submit="review_default" class="mt-4">
        <.md_text_field
          id="default-amount"
          name="default[amount]"
          value={@popup.typed}
          label="Untung per layanan (Rp)"
          supporting="Kosongkan supaya produk yang belum diatur tidak dijual."
          inputmode="numeric"
          autocomplete="off"
          phx-hook="MoneyInput"
          data-strict
          errors={List.wrap(@popup.error)}
        />
      </form>
      <:actions>
        <.md_button variant="text" type="button" phx-click="cancel_default">Batal</.md_button>
        <.md_button type="submit" form="default-form">Lanjut</.md_button>
      </:actions>
    </.md_dialog>
    """
  end

  defp default_dialog(assigns) do
    ~H"""
    <.md_dialog id="default-review-dialog" show on_cancel={JS.push("cancel_default")}>
      <:title>Ubah untung bawaan usaha?</:title>
      <div class="mt-4 space-y-3 text-body-md">
        <p class="text-title-md tabular-nums">
          Dari {default_label(@now)} menjadi {default_label(@popup.amount)}.
        </p>
        <p :if={@popup.amount}>
          Berlaku untuk {@popup.organizations} usaha di layanan pusat, pada produk yang belum diatur adminnya.
        </p>
        <p :if={@popup.amount && Decimal.equal?(@popup.amount, 0)}>
          Dijual persis seharga harga usaha: untung usaha Rp 0.
        </p>
        <p :if={is_nil(@popup.amount)}>
          Produk yang belum diatur berhenti dijual di {@popup.organizations} usaha.
        </p>
      </div>
      <:actions>
        <.md_button variant="text" type="button" phx-click="cancel_default">Batal</.md_button>
        <.md_button type="button" phx-click="save_default" phx-disable-with="Menyimpan...">
          Simpan
        </.md_button>
      </:actions>
    </.md_dialog>
    """
  end
end
