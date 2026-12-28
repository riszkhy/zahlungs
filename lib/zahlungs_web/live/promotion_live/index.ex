defmodule ZahlungsWeb.PromotionLive.Index do
  @moduledoc """
  Promotions, admin only: percent or rupiah off products or categories, "buy X,
  get Y free" among them, or something off a note from a minimum spend, for a
  date range, in all stores or chosen ones; and the limit on a cashier's manual
  discount. The form is inline (no live component), and products are picked by
  searching.

  The kind decides which fields the form shows, so it follows what is typed
  (`change`). What was typed in the fields of the other kinds is kept in `typed`,
  as text: casting would read "1.500" as 1.5. A minimum spend has no products or
  categories; what was picked stays in the page, hidden, for when the kind
  changes back.

  After a lost connection the browser sends the form again (`recover`), with the
  picked products, which the new page doesn't know.
  """
  use ZahlungsWeb, :live_view

  alias Zahlungs.{Catalog, Promotions, Stores}
  alias Zahlungs.Promotions.Promotion
  alias ZahlungsWeb.AmountInput

  @kinds [
    {"Persen (%)", "percent"},
    {"Rupiah per barang", "amount"},
    {"Beli X gratis Y", "buy_get"},
    {"Minimal belanja, potong Rp", "spend_amount"},
    {"Minimal belanja, potong %", "spend_percent"}
  ]

  @impl true
  def mount(_params, _session, socket) do
    org_id = socket.assigns.current_user.organization_id

    {:ok,
     socket
     |> assign(
       kinds: @kinds,
       category_options: Catalog.category_options(),
       store_options: Stores.store_options(),
       limit: format_limit(Promotions.cashier_discount_limit(org_id)),
       product_query: "",
       product_results: [],
       picked: []
     )
     |> load_promotions()}
  end

  @impl true
  def handle_params(params, _url, socket) do
    {:noreply, apply_action(socket, socket.assigns.live_action, params)}
  end

  defp apply_action(socket, :index, _params) do
    assign(socket, page_title: "Promo", promotion: nil, form: nil, picked: [])
  end

  defp apply_action(socket, :new, _params) do
    today = Zahlungs.LocalTime.today(socket.assigns.current_scope.store)
    promotion = %Promotion{starts_on: today, ends_on: Date.add(today, 6)}

    socket
    |> assign(page_title: "Promo baru", picked: [], typed: typed(promotion))
    |> put_form(promotion)
  end

  defp apply_action(socket, :edit, %{"id" => id}) do
    promotion = Promotions.get_promotion!(id)

    picked = for %{product: %{id: id, name: name}} <- promotion.targets, do: %{id: id, name: name}

    socket
    |> assign(page_title: "Ubah promo", picked: picked, typed: typed(promotion))
    |> put_form(promotion)
  end

  defp typed(promotion) do
    %{
      "value" => typed_value(promotion),
      "buy_quantity" => promotion.buy_quantity || 2,
      "free_quantity" => promotion.free_quantity || 1,
      "min_spend" => AmountInput.show(promotion.min_spend),
      "max_discount" => AmountInput.show(promotion.max_discount),
      "category_ids" => promotion.category_ids
    }
  end

  # The 0 of a "buy X, get Y free" is nothing to start another kind with.
  defp typed_value(%Promotion{kind: "buy_get"}), do: ""

  defp typed_value(%Promotion{kind: kind, value: value}),
    do: AmountInput.show(value, if(percent?(kind), do: "percent", else: "amount"))

  # A form sends nothing for boxes that are all empty.
  defp keep_typed(socket, params) do
    typed = socket.assigns.typed
    params = params |> Map.put_new("category_ids", []) |> Map.take(Map.keys(typed))
    assign(socket, :typed, Map.merge(typed, params))
  end

  defp put_form(socket, promotion, changeset \\ nil) do
    assign(socket,
      promotion: promotion,
      form: to_form(changeset || Promotions.change_promotion(promotion))
    )
  end

  @impl true
  def handle_event("product_search", %{"q" => q}, socket) do
    results =
      if String.trim(q) == "",
        do: [],
        else: Catalog.list_products(socket.assigns.current_scope, search: q, limit: 8)

    {:noreply, assign(socket, product_query: q, product_results: results)}
  end

  def handle_event("add_product", %{"id" => id}, socket) do
    id = to_int(id)

    picked =
      case Enum.find(socket.assigns.product_results, &(&1.id == id)) do
        nil -> socket.assigns.picked
        product -> Enum.uniq_by(socket.assigns.picked ++ [%{id: id, name: product.name}], & &1.id)
      end

    {:noreply, assign(socket, picked: picked, product_query: "", product_results: [])}
  end

  def handle_event("remove_product", %{"id" => id}, socket) do
    id = to_int(id)
    {:noreply, assign(socket, :picked, Enum.reject(socket.assigns.picked, &(&1.id == id)))}
  end

  def handle_event("change", %{"promotion" => params}, socket) do
    promotion = socket.assigns.promotion
    changeset = Promotions.change_promotion(promotion, with_targets(params, socket))

    {:noreply, socket |> keep_typed(params) |> put_form(promotion, changeset)}
  end

  def handle_event("recover", %{"promotion" => params}, socket) do
    socket = assign(socket, :picked, picked_again(params["product_ids"], socket))
    handle_event("change", %{"promotion" => params}, socket)
  end

  def handle_event("save", %{"promotion" => params}, socket) do
    socket = keep_typed(socket, params)

    case read_amounts(params) do
      {:ok, params} -> save(socket, params)
      {:error, message} -> {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("toggle_active", %{"id" => id}, socket) do
    promotion = Promotions.get_promotion!(to_int(id))

    case Promotions.set_active(socket.assigns.current_user, promotion, not promotion.active) do
      {:ok, _} -> {:noreply, load_promotions(socket)}
      {:error, _} -> {:noreply, put_flash(socket, :error, "Promo tidak bisa diubah.")}
    end
  end

  def handle_event("save_limit", %{"limit" => limit}, socket) do
    case Promotions.set_cashier_discount_limit(socket.assigns.current_user, limit) do
      {:ok, organization} ->
        {:noreply,
         socket
         |> assign(:limit, format_limit(organization.max_cashier_discount_percent))
         |> put_flash(:info, "Batas diskon kasir disimpan.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Batas harus antara 0 dan 100, atau kosong.")}
    end
  end

  # The amounts as the context takes them; an unclear one is named.
  defp read_amounts(params) do
    kind = params["kind"]

    params =
      if percent?(kind),
        do: Map.put(params, "value", AmountInput.typed(params["value"], "percent")),
        else: params

    Enum.reduce_while(rupiah_fields(kind), {:ok, params}, fn {field, name}, {:ok, params} ->
      case AmountInput.strict(params[field]) do
        {:ok, amount} -> {:cont, {:ok, Map.put(params, field, amount)}}
        {:error, message} -> {:halt, {:error, "#{name}: #{message}."}}
      end
    end)
  end

  defp rupiah_fields("buy_get"), do: []
  defp rupiah_fields("percent"), do: []

  defp rupiah_fields("spend_amount"),
    do: [{"min_spend", "Minimal belanja"}, {"value", "Potongan"}]

  defp rupiah_fields("spend_percent"),
    do: [{"min_spend", "Minimal belanja"}, {"max_discount", "Maksimal potongan"}]

  defp rupiah_fields(_kind), do: [{"value", "Nilai"}]

  defp save(socket, params) do
    user = socket.assigns.current_user
    params = with_targets(params, socket)

    result =
      case socket.assigns.promotion do
        %Promotion{id: nil} -> Promotions.create_promotion(user, params)
        promotion -> Promotions.update_promotion(user, promotion, params)
      end

    case result do
      {:ok, _promotion} ->
        {:noreply,
         socket
         |> put_flash(:info, "Promo disimpan.")
         |> load_promotions()
         |> push_patch(to: ~p"/admin/promotions")}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply,
         put_form(socket, socket.assigns.promotion, Map.put(changeset, :action, :insert))}

      {:error, :unauthorized} ->
        {:noreply, put_flash(socket, :error, "Hanya admin yang bisa mengatur promo.")}
    end
  end

  # Only on `recover`: a `change` may be older than the last product picked.
  defp picked_again(ids, socket) do
    ids = for text <- List.wrap(ids), {id, ""} <- [Integer.parse(text)], do: id
    stored = Enum.filter(socket.assigns.picked, &(&1.id in ids))
    missing = ids -- Enum.map(stored, & &1.id)

    found =
      if missing == [],
        do: [],
        else: Catalog.list_products(socket.assigns.current_scope, ids: missing)

    stored ++ Enum.map(found, &%{id: &1.id, name: &1.name})
  end

  # A form sends nothing for boxes that are all empty.
  defp with_targets(params, socket) do
    params
    |> Map.put("product_ids", Enum.map(socket.assigns.picked, & &1.id))
    |> Map.put_new("category_ids", [])
    |> Map.put_new("store_ids", [])
  end

  defp value_label("spend_amount"), do: "Potongan (Rp)"
  defp value_label("spend_percent"), do: "Potongan (%)"
  defp value_label(_kind), do: "Nilai"

  defp percent?(kind), do: kind in ["percent", "spend_percent"]
  defp kind(form), do: to_string(form[:kind].value)
  defp buy_get?(form), do: kind(form) == "buy_get"
  defp spend?(form), do: Promotion.spend?(kind(form))

  # The ids are numbers from the database, text from the form.
  defp ticked?(ids, id), do: to_string(id) in Enum.map(ids || [], &to_string/1)

  defp load_promotions(socket), do: assign(socket, :rows, Promotions.list_promotions())

  defp to_int(id) when is_integer(id), do: id
  defp to_int(id) when is_binary(id), do: String.to_integer(id)

  defp format_limit(nil), do: ""
  defp format_limit(limit), do: limit |> Decimal.normalize() |> Decimal.to_string(:normal)

  defp status_label(:running), do: "Berjalan"
  defp status_label(:scheduled), do: "Terjadwal"
  defp status_label(:ended), do: "Selesai"
  defp status_label(:inactive), do: "Nonaktif"

  defp status_class(:running), do: "bg-green-100 text-green-800"
  defp status_class(:scheduled), do: "bg-blue-100 text-blue-800"
  defp status_class(_), do: "bg-gray-100 text-gray-600"

  defp off_label(%Promotion{kind: "percent", value: value}),
    do: "−#{value |> Decimal.normalize() |> Decimal.to_string(:normal)}%"

  defp off_label(%Promotion{kind: "amount", value: value}),
    do: "−#{format_money(value)} / barang"

  defp off_label(promotion), do: Promotion.offer(promotion)

  defp targets_label(%Promotion{targets: targets} = promotion) do
    if Promotion.spend?(promotion),
      do: "Semua barang",
      else: targets |> Enum.map(&target_label/1) |> Enum.reject(&is_nil/1) |> Enum.join(", ")
  end

  defp target_label(%{product: %{name: name}}), do: name
  defp target_label(%{category: %{name: name}}), do: "Kategori #{name}"
  defp target_label(_target), do: nil

  defp stores_label(%Promotion{all_stores: true}), do: "Semua cabang"
  defp stores_label(%Promotion{stores: stores}), do: Enum.map_join(stores, ", ", & &1.store.name)

  defp date(date), do: Calendar.strftime(date, "%d/%m/%Y")

  @impl true
  def render(assigns) do
    ~H"""
    <.header>
      Promo
      <:subtitle>Potongan atau barang gratis otomatis (khusus admin)</:subtitle>
      <:actions>
        <.link patch={~p"/admin/promotions/new"}>
          <.button>Promo baru</.button>
        </.link>
      </:actions>
    </.header>

    <form id="discount-limit" phx-submit="save_limit" class="mt-4 flex flex-wrap items-end gap-2 text-sm">
      <label>
        Batas diskon manual kasir (% dari subtotal setelah promo; kosong = tanpa batas)
        <input type="number" name="limit" min="0" max="100" step="0.01" value={@limit} class="form-control h-11 w-32" />
      </label>
      <button type="submit" class="chip">Simpan batas</button>
    </form>

    <.table id="promotions" rows={@rows}>
      <:col :let={row} label="Promo">
        <span class="font-medium">{row.promotion.name}</span>
        <div class="text-xs text-gray-500">{targets_label(row.promotion)}</div>
      </:col>
      <:col :let={row} label="Potongan">{off_label(row.promotion)}</:col>
      <:col :let={row} label="Tanggal">
        {date(row.promotion.starts_on)} – {date(row.promotion.ends_on)}
      </:col>
      <:col :let={row} label="Cabang">{stores_label(row.promotion)}</:col>
      <:col :let={row} label="Status">
        <span class={["rounded px-2 py-0.5 text-xs", status_class(row.status)]}>
          {status_label(row.status)}
        </span>
      </:col>
      <:action :let={row}>
        <.link patch={~p"/admin/promotions/#{row.promotion.id}/edit"}>Ubah</.link>
      </:action>
      <:action :let={row}>
        <.link phx-click={JS.push("toggle_active", value: %{id: row.promotion.id})}>
          {if row.promotion.active, do: "Nonaktifkan", else: "Aktifkan"}
        </.link>
      </:action>
    </.table>

    <.modal
      :if={@live_action in [:new, :edit]}
      id="promotion-modal"
      show
      on_cancel={JS.patch(~p"/admin/promotions")}
    >
      <.header>{@page_title}</.header>

      <div id="promotion-products" class="mt-4 text-sm" hidden={spend?(@form)}>
        <p class="font-medium">Produk</p>
        <div :if={@picked != []} class="mt-1 flex flex-wrap gap-2">
          <span :for={p <- @picked} class="chip chip-sm-active max-w-full !rounded-2xl !pr-0">
            <span class="min-w-0 break-words py-1">{p.name}</span>
            <button
              type="button"
              phx-click={JS.push("remove_product", value: %{id: p.id})}
              aria-label={"Hapus #{p.name}"}
              class="inline-flex h-11 w-11 shrink-0 items-center justify-center rounded-full text-xl hover:bg-green-100"
            >
              ×
            </button>
          </span>
        </div>
        <form phx-change="product_search" phx-submit="product_search" class="mt-2">
          <input type="search" name="q" value={@product_query} placeholder="Cari produk (nama / SKU)" phx-debounce="250" autocomplete="off" class="form-control" />
        </form>
        <div :if={@product_results != []} class="mt-1 divide-y divide-gray-100 rounded border border-gray-200">
          <button
            :for={p <- @product_results}
            type="button"
            phx-click={JS.push("add_product", value: %{id: p.id})}
            class="block w-full px-2 py-1.5 text-left hover:bg-gray-50"
          >
            {p.name}
            <span :if={p.consignment} class="text-xs text-gray-500">(titipan, tidak kena promo)</span>
          </button>
        </div>
      </div>

      <.form
        for={@form}
        id="promotion-form"
        phx-change="change"
        phx-auto-recover="recover"
        phx-submit="save"
        class="mt-4"
      >
        <input :for={p <- @picked} type="hidden" name="promotion[product_ids][]" value={p.id} />
        <.input field={@form[:name]} type="text" label="Nama promo" required />
        <div class="grid grid-cols-2 gap-3">
          <div class={spend?(@form) && "col-span-2"}>
            <.input field={@form[:kind]} type="select" label="Jenis" options={@kinds} />
          </div>
          <div :if={buy_get?(@form)} class="grid grid-cols-2 gap-3">
            <.input
              field={@form[:buy_quantity]}
              type="number"
              min="1"
              max="99"
              value={@typed["buy_quantity"]}
              label="Beli"
            />
            <.input
              field={@form[:free_quantity]}
              type="number"
              min="1"
              max="99"
              value={@typed["free_quantity"]}
              label="Gratis"
            />
          </div>
          <.input
            :if={spend?(@form)}
            field={@form[:min_spend]}
            type="text"
            inputmode="decimal"
            value={@typed["min_spend"]}
            label="Minimal belanja"
          />
          <.input
            :if={not buy_get?(@form)}
            field={@form[:value]}
            type="text"
            inputmode="decimal"
            value={@typed["value"]}
            label={value_label(kind(@form))}
          />
          <div :if={kind(@form) == "spend_percent"} class="col-span-2">
            <.input
              field={@form[:max_discount]}
              type="text"
              inputmode="decimal"
              value={@typed["max_discount"]}
              label="Maksimal potongan (boleh kosong)"
            />
          </div>
          <p :if={spend?(@form)} class="col-span-2 text-xs text-gray-500">
            Dihitung dari semua barang di nota setelah promo produk, tanpa barang titipan. Satu potongan per nota, tidak berlaku kelipatan.
          </p>
          <p :if={buy_get?(@form)} class="col-span-2 text-xs text-gray-500">
            Semua produk dan kategori yang dipilih dihitung bersama; yang gratis adalah yang termurah.
          </p>
          <.input field={@form[:starts_on]} type="date" label="Mulai" />
          <.input field={@form[:ends_on]} type="date" label="Selesai" />
        </div>

        <fieldset id="promotion-categories" class="mt-3 text-sm" hidden={spend?(@form)}>
          <legend class="font-medium">Kategori</legend>
          <label :for={{name, id} <- @category_options} class="mr-3 inline-flex items-center gap-1">
            <input
              type="checkbox"
              name="promotion[category_ids][]"
              value={id}
              checked={ticked?(@typed["category_ids"], id)}
            />
            {name}
          </label>
        </fieldset>
        <p :for={msg <- Enum.map(@form[:product_ids].errors, &translate_error/1)} class="mt-1 text-sm text-red-600">
          {msg}
        </p>

        <.input field={@form[:all_stores]} type="checkbox" label="Semua cabang" />
        <fieldset class="text-sm">
          <legend class="font-medium">Atau cabang tertentu</legend>
          <label :for={{name, id} <- @store_options} class="mr-3 inline-flex items-center gap-1">
            <input
              type="checkbox"
              name="promotion[store_ids][]"
              value={id}
              checked={ticked?(@form[:store_ids].value, id)}
            />
            {name}
          </label>
        </fieldset>
        <p :for={msg <- Enum.map(@form[:store_ids].errors, &translate_error/1)} class="mt-1 text-sm text-red-600">
          {msg}
        </p>

        <.input field={@form[:active]} type="checkbox" label="Aktif" />

        <div class="mt-6">
          <.button phx-disable-with="Menyimpan...">Simpan</.button>
        </div>
      </.form>
    </.modal>
    """
  end
end
