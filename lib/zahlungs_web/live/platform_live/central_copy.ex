defmodule ZahlungsWeb.PlatformLive.CentralCopy do
  @moduledoc """
  "Salin dari usaha": the platform operator picks an organization, then which
  of its service products to copy into the central list, with one margin for
  all of them (`Zahlungs.CentralServices.copy/4`).
  """
  use ZahlungsWeb, :live_view

  alias Zahlungs.{CentralServices, Services, ServiceWallets}
  alias ZahlungsWeb.AmountInput
  alias ZahlungsWeb.PlatformLive.CentralServices, as: ListPage

  @margins %{
    "margin_type" => "amount",
    "margin_value" => "",
    "price_rounding" => "0",
    "bill_fee" => ""
  }

  @impl true
  def mount(_params, _session, socket) do
    {:ok,
     assign(socket,
       page_title: "Salin dari usaha",
       search: "",
       organizations: [],
       copyable: nil,
       ticked: MapSet.new(),
       values: @margins,
       errors: []
     )}
  end

  @impl true
  def handle_params(params, _url, socket),
    do: {:noreply, open(socket, socket.assigns.live_action, params)}

  defp open(socket, :index, _params), do: socket |> assign(:copyable, nil) |> load_organizations()

  defp open(socket, :show, %{"id" => id}) do
    case CentralServices.copyable(socket.assigns.current_user, id) do
      {:ok, copyable} ->
        assign(socket,
          copyable: copyable,
          ticked: ids(copyable),
          values: @margins,
          errors: []
        )

      {:error, _reason} ->
        socket
        |> load_organizations()
        |> put_flash(:error, "Usaha tidak ditemukan.")
        |> push_patch(to: ~p"/platform/services/copy")
    end
  end

  defp ids(copyable), do: MapSet.new(copyable.products, & &1.id)

  defp load_organizations(socket) do
    %{current_user: operator, search: search} = socket.assigns
    {:ok, wallets} = ServiceWallets.list_wallets(operator, search: search)
    assign(socket, :organizations, Enum.map(wallets, & &1.organization))
  end

  @impl true
  def handle_event("search", %{"q" => q}, socket),
    do: {:noreply, socket |> assign(:search, q) |> load_organizations()}

  def handle_event("tick", %{"all" => all}, socket) do
    ticked = if all == "true", do: ids(socket.assigns.copyable), else: MapSet.new()
    {:noreply, assign(socket, :ticked, ticked)}
  end

  # A margin typed as rupiah means something else as a percent.
  def handle_event("change", %{"copy" => params}, socket) do
    before = socket.assigns.values["margin_type"]
    socket = typed(socket, params)

    if socket.assigns.values["margin_type"] == before,
      do: {:noreply, socket},
      else: {:noreply, update(socket, :values, &Map.put(&1, "margin_value", ""))}
  end

  def handle_event("save", %{"copy" => params}, socket) do
    socket = typed(socket, params)
    {margins, errors} = margins(socket.assigns.values, socket)

    {:noreply, if(errors == [], do: copy(socket, margins), else: assign(socket, :errors, errors))}
  end

  # An unticked box sends nothing, so what is sent is what is ticked.
  defp typed(socket, params) do
    sent = params["ids"] || []

    ticked =
      for %{id: id} <- socket.assigns.copyable.products, to_string(id) in sent, do: id

    values = Map.merge(socket.assigns.values, Map.take(params, Map.keys(@margins)))
    assign(socket, ticked: MapSet.new(ticked), values: values, errors: [])
  end

  # The amounts as plain numbers; only those the ticked products use.
  defp margins(values, socket) do
    percent? = values["margin_type"] == "percent"

    [
      {:margin_value, percent?, any_ticked?(socket.assigns, false)},
      {:bill_fee, false, any_ticked?(socket.assigns, true)}
    ]
    |> Enum.filter(fn {_field, _percent?, used?} -> used? end)
    |> Enum.reduce({values, []}, fn {field, percent?, _used?}, {margins, errors} ->
      key = to_string(field)

      case read_amount(values[key], percent?) do
        {:ok, amount} -> {Map.put(margins, key, amount), errors}
        {:error, message} -> {margins, [{field, {message, []}} | errors]}
      end
    end)
  end

  defp read_amount(value, true), do: {:ok, AmountInput.typed(value, "percent")}
  defp read_amount(value, false), do: AmountInput.strict(value)

  defp any_ticked?(%{copyable: copyable, ticked: ticked}, bill?),
    do: Enum.any?(copyable.products, &(&1.id in ticked and Services.Product.bill?(&1) == bill?))

  defp copy(socket, margins) do
    %{current_user: operator, copyable: %{organization: organization}, ticked: ticked} =
      socket.assigns

    case CentralServices.copy(operator, organization.id, MapSet.to_list(ticked), margins) do
      {:ok, count} ->
        socket
        |> put_flash(:info, "#{count} produk disalin.")
        |> push_navigate(to: ~p"/platform/services")

      {:error, :none_chosen} ->
        put_flash(socket, :error, "Pilih produk yang akan disalin.")

      {:error, :changed} ->
        reload(socket)

      {:error, %Ecto.Changeset{} = changeset} ->
        refused(socket, changeset)

      {:error, _reason} ->
        put_flash(socket, :error, "Produk tidak bisa disalin.")
    end
  end

  defp reload(socket) do
    %{current_user: operator, copyable: %{organization: organization}} = socket.assigns

    case CentralServices.copyable(operator, organization.id) do
      {:ok, copyable} ->
        socket
        |> assign(:copyable, copyable)
        |> update(:ticked, &MapSet.intersection(&1, ids(copyable)))
        |> put_flash(:error, "Daftarnya berubah sejak dibuka. Periksa lagi, lalu salin.")

      {:error, _reason} ->
        put_flash(socket, :error, "Produk tidak bisa disalin.")
    end
  end

  defp refused(socket, %{errors: errors} = changeset) do
    product = Ecto.Changeset.apply_changes(changeset)
    field = if product.category == "tagihan", do: :bill_fee, else: :margin_value

    case errors do
      [{:margin_value, error} | _] ->
        assign(socket, :errors, [{field, error}])

      [{_field, {message, _opts}} | _] ->
        put_flash(socket, :error, "#{product.name} tidak bisa disalin: #{message}.")
    end
  end

  defp category_label(category) do
    Enum.find_value(Services.categories(), category, fn {value, label} ->
      if value == category, do: label
    end)
  end

  @impl true
  def render(%{copyable: nil} = assigns) do
    ~H"""
    <div class="md3 -m-6 rounded-xl bg-surface p-4 text-on-surface sm:p-6">
      <.back to={~p"/platform/services"}>Layanan pusat</.back>
      <h1 class="mt-2 text-title-lg">Salin dari usaha</h1>
      <p class="mt-1 max-w-xl text-body-md text-on-surface-variant">
        Pilih usaha yang produk layanannya mau disalin. Produk usaha dengan kode yang sama
        langsung mengikuti daftar pusat; untungnya tetap.
      </p>
      <form id="copy-search" phx-change="search" phx-submit="search" class="mt-4 max-w-xl">
        <.md_search
          id="copy-search-q"
          name="q"
          value={@search}
          placeholder="Cari usaha..."
          aria-label="Cari usaha"
          autocomplete="off"
          phx-debounce="300"
        />
      </form>
      <p :if={@organizations == []} class="mt-6 text-body-md text-on-surface-variant">
        {if String.trim(@search) == "", do: "Belum ada usaha aktif.", else: "Tidak ada usaha dengan nama itu."}
      </p>
      <ul
        :if={@organizations != []}
        class="mt-4 max-w-xl divide-y divide-outline-variant rounded-md3-lg bg-surface-container-lowest"
      >
        <li :for={organization <- @organizations}>
          <.link
            patch={~p"/platform/services/copy/#{organization.id}"}
            class="md-state flex min-h-[48px] items-center break-words px-4 py-3 text-title-sm"
          >
            {organization.name}
          </.link>
        </li>
      </ul>
    </div>
    """
  end

  def render(assigns) do
    ~H"""
    <div class="md3 -m-6 rounded-xl bg-surface p-4 text-on-surface sm:p-6">
      <.back to={~p"/platform/services/copy"}>Pilih usaha lain</.back>
      <h1 class="mt-2 break-words text-title-lg">Salin dari {@copyable.organization.name}</h1>
      <ul class="mt-1 text-body-md text-on-surface-variant">
        <li :if={@copyable.without_code > 0}>
          {@copyable.without_code} produk tanpa kode SBI tidak bisa disalin.
        </li>
        <li :if={@copyable.already > 0}>
          {@copyable.already} produk sudah ada di daftar pusat.
        </li>
        <li :if={@copyable.repeated > 0}>
          {@copyable.repeated} produk memakai kode yang sama dengan produk lain di bawah.
        </li>
      </ul>

      <p :if={@copyable.products == []} class="mt-6 text-body-md">
        Tidak ada produk yang bisa disalin.
      </p>

      <form
        :if={@copyable.products != []}
        id="copy-form"
        phx-change="change"
        phx-submit="save"
        class="mt-4 max-w-2xl"
      >
        <fieldset class="grid gap-3 sm:grid-cols-2">
          <legend class="mb-2 text-title-md">Untung Anda</legend>
          <.md_text_field
            id="copy-margin-type"
            type="select"
            name="copy[margin_type]"
            value={@values["margin_type"]}
            label="Jenis untung"
            options={[{"Rupiah", "amount"}, {"Persen dari modal", "percent"}]}
          />
          <%!-- Two fields, so the rupiah one's hook never touches a percent. --%>
          <.md_text_field
            :if={@values["margin_type"] != "percent"}
            id="copy-margin-amount"
            name="copy[margin_value]"
            value={@values["margin_value"]}
            label="Untung per produk"
            inputmode="decimal"
            autocomplete="off"
            phx-hook="MoneyInput"
            data-strict
            errors={translate_errors(@errors, :margin_value)}
          />
          <.md_text_field
            :if={@values["margin_type"] == "percent"}
            id="copy-margin-percent"
            name="copy[margin_value]"
            value={@values["margin_value"]}
            label="Untung per produk (%)"
            inputmode="decimal"
            autocomplete="off"
            errors={translate_errors(@errors, :margin_value)}
          />
          <.md_text_field
            :if={Enum.any?(@copyable.products, &Services.Product.bill?/1)}
            id="copy-bill-fee"
            name="copy[bill_fee]"
            value={@values["bill_fee"]}
            label="Biaya pengelola tagihan per bulan"
            inputmode="decimal"
            autocomplete="off"
            phx-hook="MoneyInput"
            data-strict
            errors={translate_errors(@errors, :bill_fee)}
          />
          <.md_text_field
            id="copy-rounding"
            type="select"
            name="copy[price_rounding]"
            value={@values["price_rounding"]}
            label="Pembulatan harga usaha"
            options={ListPage.rounding_options()}
          />
        </fieldset>
        <p class="mt-2 text-body-sm text-on-surface-variant">
          Untung milik usaha tidak ikut disalin. Untung tiap produk bisa diubah sesudahnya.
        </p>

        <div class="mt-6 flex flex-wrap items-center gap-2">
          <h2 class="flex-1 text-title-md">
            Produk ({MapSet.size(@ticked)} dari {length(@copyable.products)} dipilih)
          </h2>
          <.md_button variant="text" type="button" phx-click="tick" phx-value-all="true">
            Pilih semua
          </.md_button>
          <.md_button variant="text" type="button" phx-click="tick" phx-value-all="false">
            Kosongkan
          </.md_button>
        </div>
        <ul class="mt-2 divide-y divide-outline-variant rounded-md3-lg bg-surface-container-lowest">
          <li :for={product <- @copyable.products}>
            <label class="flex min-h-[48px] items-center gap-3 px-4 py-2">
              <input
                type="checkbox"
                id={"copy-#{product.id}"}
                name="copy[ids][]"
                value={product.id}
                checked={product.id in @ticked}
                class="form-checkbox"
              />
              <span class="min-w-0 flex-1">
                <span class="block break-words text-title-sm">{product.name}</span>
                <span class="block break-words text-body-sm text-on-surface-variant">
                  {category_label(product.category)} · {product.provider_code}
                  <span :if={not product.active}>· Nonaktif</span>
                </span>
              </span>
              <span class="shrink-0 text-body-md tabular-nums">
                {if Services.Product.bill?(product), do: "Admin", else: "Modal"} {format_price(
                  product.cost
                )}
              </span>
            </label>
          </li>
        </ul>

        <.md_button type="submit" phx-disable-with="Menyalin..." class="mt-4">
          Salin {MapSet.size(@ticked)} produk
        </.md_button>
      </form>
    </div>
    """
  end

  attr :to, :string, required: true
  slot :inner_block, required: true

  defp back(assigns) do
    ~H"""
    <.md_button variant="text" navigate={@to} class="-ml-3">
      <:icon><.md_icon name="arrow_back" class="size-5" /></:icon>
      {render_slot(@inner_block)}
    </.md_button>
    """
  end
end
