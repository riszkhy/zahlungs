defmodule ZahlungsWeb.ServiceLive.Index do
  @moduledoc """
  The cashier's Layanan screen (PPOB). Sells in the open shift's store, from
  that store's deposit account; both come from the shift (see
  `Zahlungs.Services.record/3`).

  - **Manual account (Fase 0):** pick a service, enter the number, take the
    money and record it; after the top-up in the provider's own app, mark it
    done (with the token or serial number) or failed.
  - **Api account (Fase 1):** a PLN bill is checked with the provider first
    (Cek tagihan) and paid from that answer; every service is sent to the
    provider, whose answer arrives by itself (`Zahlungs.Services.subscribe/1`).
    Pending ones can be checked now; failed ones wait under "Perlu
    dikembalikan" until the cashier confirms the money went back.
  """
  use ZahlungsWeb, :live_view

  alias Zahlungs.{CentralServices, Organizations, Services, Shifts, Stores}
  alias Zahlungs.Services.{Brand, Product}
  alias ZahlungsWeb.{AmountInput, ServiceCorrection, TransferRefusal}

  @transfer_refusals TransferRefusal.reasons()

  @blank_form %{
    "customer_ref" => "",
    "months" => "1",
    "bill_amount" => "",
    "payment_method" => "cash",
    "transfer_account_id" => "",
    "amount_paid" => ""
  }

  @reset "Layanan di toko ini baru saja diatur ulang pengelola. Pilih produk lagi."

  @impl true
  def mount(_params, _session, socket) do
    shift = Shifts.current_shift(socket.assigns.current_user)
    store = shift && Stores.get_store!(shift.store_id)

    if connected?(socket) && store do
      Services.subscribe(store.id)
      Services.subscribe_selling(store.organization_id)
    end

    {:ok,
     socket
     |> assign(page_title: "Layanan", shift: shift, store: store)
     |> assign_selling(store && Services.selling(store))
     |> assign(category: "pulsa", brand: nil, selected: nil, form: @blank_form, panel_open: false)
     |> assign(preview: nil, inquiry: nil, brand_prefixes: Services.brand_prefixes())
     |> assign(confirming: false, confirm_account: nil)
     |> load_methods()
     |> load_products()
     |> load_transactions()}
  end

  @impl true
  def handle_event("set_category", %{"category" => category}, socket) do
    if category in Product.categories() do
      {:noreply,
       socket
       |> assign(category: category, brand: nil, selected: nil, preview: nil, inquiry: nil)
       |> assign(:panel_open, false)
       |> load_products()}
    else
      {:noreply, socket}
    end
  end

  def handle_event("select", %{"id" => id}, socket) do
    selected = Enum.find(socket.assigns.products, &(to_string(&1.id) == to_string(id)))

    {:noreply,
     socket |> assign(selected: selected, inquiry: nil, panel_open: selected != nil) |> preview()}
  end

  # Portrait: the panel slides over the tiles (beside them on a wide screen,
  # where this changes nothing).
  def handle_event("toggle_panel", _params, socket) do
    {:noreply,
     assign(socket, :panel_open, socket.assigns.selected != nil and not socket.assigns.panel_open)}
  end

  def handle_event("change", %{"service" => params}, socket) do
    form = clean(params, socket.assigns.form)

    {:noreply,
     socket |> assign(:form, form) |> detect_brand() |> drop_stale_inquiry() |> preview()}
  end

  def handle_event("clear_number", _params, socket) do
    form = %{socket.assigns.form | "customer_ref" => ""}

    {:noreply, socket |> assign(form: form, brand: nil) |> drop_stale_inquiry() |> preview()}
  end

  # "" shows every product, "other" the ones without a brand.
  def handle_event("set_brand", %{"brand" => brand}, socket) do
    if brand in ["", "other" | Brand.keys()] do
      {:noreply, socket |> assign(:brand, if(brand != "", do: brand)) |> keep_selected()}
    else
      {:noreply, socket}
    end
  end

  def handle_event("inquire", %{"service" => params}, socket) do
    form = clean(params, socket.assigns.form)
    socket = assign(socket, :form, form)

    case socket.assigns.selected do
      nil ->
        {:noreply, put_flash(socket, :error, "Pilih produk dulu.")}

      product ->
        case Services.inquire(socket.assigns.current_user, product.id, form["customer_ref"],
               months: form["months"]
             ) do
          {:ok, inquiry} ->
            {:noreply,
             socket
             |> assign(inquiry: inquiry, form: %{form | "customer_ref" => inquiry.customer_ref})
             |> preview()}

          {:error, reason} ->
            {:noreply,
             socket |> assign(:inquiry, nil) |> put_flash(:error, error_message(reason))}
        end
    end
  end

  # Paying is two steps: the popup says what is about to happen, and only its
  # confirmation records the service (and sends it, on an api account).
  def handle_event("review", %{"service" => params}, socket) do
    # Read the accounts again: the popup reads out the number to pay to.
    socket =
      socket |> load_methods() |> assign(:form, clean(params, socket.assigns.form)) |> preview()

    case review_problem(socket.assigns) do
      nil ->
        {:noreply,
         assign(socket, confirming: true, confirm_account: transfer_account(socket.assigns))}

      message ->
        {:noreply, put_flash(socket, :error, message)}
    end
  end

  def handle_event("cancel_record", _params, socket),
    do: {:noreply, assign(socket, :confirming, false)}

  # Not confirming (any more): a second click on the way, or a stale screen.
  def handle_event("confirm_record", _params, %{assigns: %{confirming: false}} = socket),
    do: {:noreply, socket}

  def handle_event("confirm_record", _params, socket) do
    form = socket.assigns.form
    socket = assign(socket, :confirming, false)

    case socket.assigns.selected do
      nil ->
        {:noreply, put_flash(socket, :error, "Pilih produk dulu.")}

      product ->
        case Services.record(socket.assigns.current_user, product.id, record_attrs(form, socket)) do
          {:ok, transaction} ->
            {:noreply,
             socket
             |> put_flash(:info, recorded_message(transaction))
             |> assign(form: @blank_form, preview: nil, inquiry: nil, panel_open: false)
             |> load_transactions()}

          {:error, :price_changed} ->
            {:noreply, socket |> assign(:form, form) |> price_changed(product)}

          {:error, :inquiry_expired} ->
            {:noreply,
             socket
             |> assign(form: form, inquiry: nil, preview: nil)
             |> put_flash(:error, error_message(:inquiry_expired))}

          # An admin turned the account off meanwhile: choose again.
          {:error, reason}
          when reason in [
                 :transfer_account_off,
                 :transfer_account_required,
                 :transfer_account_changed
               ] ->
            {:noreply,
             socket
             |> load_methods()
             |> assign(:form, %{form | "transfer_account_id" => ""})
             |> preview()
             |> then(
               &put_flash(
                 &1,
                 :error,
                 TransferRefusal.message(reason, &1.assigns.transfer_accounts)
               )
             )}

          # An admin turned the method off meanwhile: back to cash.
          {:error, :payment_method_off} ->
            {:noreply,
             socket
             |> load_methods()
             |> assign(:form, %{form | "payment_method" => "cash"})
             |> preview()
             |> put_flash(:error, error_message(:payment_method_off))}

          {:error, reason} ->
            {:noreply, socket |> assign(:form, form) |> put_flash(:error, error_message(reason))}
        end
    end
  end

  def handle_event("mark_success", %{"transaction_id" => id} = params, socket) do
    socket
    |> transaction!(id)
    |> Services.mark_success(socket.assigns.current_user, params["token_sn"])
    |> after_marking(socket, fn _ -> "Berhasil dicatat." end)
  end

  def handle_event("mark_failed", %{"transaction_id" => id} = params, socket) do
    socket
    |> transaction!(id)
    |> Services.mark_failed(socket.assigns.current_user, params["reason"])
    |> after_marking(socket, &refund_message/1)
  end

  def handle_event("check_status", %{"transaction_id" => id}, socket) do
    transaction = transaction!(socket, id)

    message =
      case Services.check_status(transaction.id) do
        {:ok, %{status: "success"}} ->
          {:info, "Berhasil."}

        {:ok, %{status: "failed"} = failed} ->
          {:info, "Gagal di penyedia. " <> refund_message(failed)}

        {:ok, %{status: "processing"}} ->
          {:info, "Masih menunggu penyedia."}

        {:ok, :already_final} ->
          {:info, "Transaksi ini sudah selesai."}
      end

    {:noreply, socket |> put_flash(elem(message, 0), elem(message, 1)) |> load_transactions()}
  end

  def handle_event("confirm_refund", %{"transaction_id" => id}, socket) do
    transaction = transaction!(socket, id)

    case Services.confirm_refund(transaction, socket.assigns.current_user) do
      {:ok, _refunded} ->
        {:noreply, socket |> put_flash(:info, "Pengembalian dicatat.") |> load_transactions()}

      {:error, reason} ->
        {:noreply, socket |> put_flash(:error, error_message(reason)) |> load_transactions()}
    end
  end

  # A service of this store changed (the provider answered, or another tab).
  @impl true
  def handle_info({:service_changed, _id}, socket), do: {:noreply, load_transactions(socket)}

  # The platform operator changed how services are sold. What was chosen, asked
  # or about to be paid belongs to the old way; the number typed stays.
  def handle_info({:selling_changed, _organization_id}, socket) do
    store = Stores.get_store!(socket.assigns.store.id)
    selling = Services.selling(store)

    if selling == socket.assigns.selling do
      {:noreply, socket}
    else
      socket = if socket.assigns.selected, do: put_flash(socket, :error, @reset), else: socket

      {:noreply,
       socket
       |> assign(store: store, selected: nil, inquiry: nil, preview: nil)
       |> assign(confirming: false, confirm_account: nil, panel_open: false)
       |> assign_selling(selling)
       |> load_products()}
    end
  end

  defp assign_selling(socket, selling) do
    assign(socket,
      selling: selling,
      sellable: selling != nil,
      api: selling != nil and selling.channel == "api"
    )
  end

  # An api bill is paid from its inquiry, kept on the server; the screen only
  # says which one.
  # What would be refused anyway, said before the popup opens.
  defp review_problem(%{selected: nil}), do: "Pilih produk dulu."
  defp review_problem(%{preview: nil}), do: error_message(:bill_required)

  defp review_problem(%{form: form, preview: preview} = assigns) do
    cond do
      not Regex.match?(~r/^\d{6,20}$/, digits(form["customer_ref"])) ->
        "Nomor tujuan harus 6–20 angka."

      form["payment_method"] == "cash" and is_nil(preview.change) ->
        error_message(:insufficient_payment)

      form["payment_method"] == "transfer" and is_nil(transfer_account(assigns)) ->
        error_message(:transfer_account_required)

      true ->
        nil
    end
  end

  defp record_attrs(form, socket) do
    account = transfer_account(socket.assigns)

    form =
      form
      |> quoted(socket)
      |> Map.put("transfer_account_id", if(account, do: "#{account.id}", else: ""))
      |> Map.put("transfer_expected", shown_label(socket.assigns[:confirm_account] || account))

    case socket.assigns.inquiry do
      nil -> form
      inquiry -> Map.put(form, "inquiry_id", inquiry.id)
    end
  end

  defp recorded_message(%{channel: "api"}), do: "Dikirim ke penyedia."

  defp recorded_message(_manual),
    do: "Dicatat. Proses di aplikasi penyedia, lalu tandai hasilnya."

  defp brand_category?(category), do: category in ~w(pulsa paket_data)

  # Pulsa and paket data: the number's prefix picks the brand. A number too
  # short to tell, or one of no known brand, leaves the choice as it was.
  defp detect_brand(
         %{assigns: %{category: category, form: form, brand_prefixes: prefixes}} = socket
       ) do
    with true <- brand_category?(category),
         brand when is_binary(brand) <- Brand.detect(form["customer_ref"], prefixes) do
      socket |> assign(:brand, brand) |> keep_selected()
    else
      _ -> socket
    end
  end

  # The number read back in groups, after the brand chosen or, without one,
  # the brand its prefix names: "Telkomsel · 0812 3456 7890".
  defp number_hint(number, brand, prefixes) do
    grouped = group_digits(digits(number))
    known = if brand in Brand.keys(), do: brand, else: Brand.detect(number, prefixes)

    if known, do: "#{Brand.label(known)} · #{grouped}", else: grouped
  end

  # A selected product of another brand is let go, so it isn't sold to this
  # number; one without a brand stays selected.
  defp keep_selected(%{assigns: %{selected: nil}} = socket), do: socket

  defp keep_selected(%{assigns: %{selected: selected, brand: brand}} = socket) do
    if selected.operator in [nil, brand] or brand in [nil, "other"],
      do: socket,
      else: assign(socket, selected: nil, preview: nil, inquiry: nil, panel_open: false)
  end

  defp shown?(_product, nil), do: true
  defp shown?(product, "other"), do: is_nil(product.operator)
  defp shown?(product, brand), do: product.operator == brand

  # A brand with no products here shows the products without a brand, never
  # another brand's: those are only for "Semua".
  defp shown_products(products, brand) do
    brand = if brand_fallback?(products, brand), do: "other", else: brand
    Enum.filter(products, &shown?(&1, brand))
  end

  defp brand_fallback?(products, brand),
    do: brand in Brand.keys() and not Enum.any?(products, &(&1.operator == brand))

  # The brands that have products and the one chosen, in the usual order, and
  # "Lainnya" when some product has none.
  defp brand_chips(products, brand) do
    operators = MapSet.new(products, & &1.operator)

    chips =
      for {label, key} <- Brand.options(), key in operators or key == brand, do: {label, key}

    if nil in operators, do: chips ++ [{"Lainnya", "other"}], else: chips
  end

  # The brand chosen, or the one the number's prefix names, against the
  # selected product's: "Nomor ini Tri, produk ini Telkomsel." A by.U product
  # fits a Telkomsel number (by.U shares its prefixes).
  defp brand_mismatch(%{operator: product_brand}, number, brand, prefixes)
       when is_binary(product_brand) do
    number_brand = if brand in Brand.keys(), do: brand, else: Brand.detect(number, prefixes)

    if number_brand != nil and number_brand != product_brand and
         {number_brand, product_brand} != {"telkomsel", "byu"} do
      "Nomor ini #{Brand.label(number_brand)}, produk ini #{Brand.label(product_brand)}."
    end
  end

  defp brand_mismatch(_product, _number, _brand, _prefixes), do: nil

  # A number changed after Cek tagihan no longer matches what was checked.
  defp drop_stale_inquiry(%{assigns: %{inquiry: nil}} = socket), do: socket

  defp drop_stale_inquiry(%{assigns: %{inquiry: inquiry, form: form}} = socket) do
    if digits(form["customer_ref"]) == inquiry.customer_ref and months_kept?(inquiry, form),
      do: socket,
      else: assign(socket, inquiry: nil, preview: nil)
  end

  # Other months than the ones checked need a new check; an inquiry without
  # months (a bill that doesn't ask) doesn't care about the field.
  defp months_kept?(%{months: nil}, _form), do: true

  defp months_kept?(%{months: months}, form) do
    case Integer.parse(form["months"] || "") do
      {^months, ""} -> true
      _ -> false
    end
  end

  # Cash comes back out of the drawer; other payments are refunded the way
  # they were paid, and never from the drawer (they never went into it).
  defp refund_message(%{payment_method: "cash", price: price}),
    do: "Kembalikan #{format_price(price)} ke pelanggan."

  defp refund_message(%{payment_method: method, price: price}),
    do:
      "Kembalikan #{format_price(price)} ke pelanggan lewat #{payment_label(method)}, bukan dari laci."

  # The payment methods the organization takes, as {value, label}; a service
  # is never sold on credit.
  defp load_methods(socket) do
    on = Organizations.paid_methods(socket.assigns.current_user.organization_id)

    assign(socket,
      methods:
        Enum.filter(Organizations.all_payment_methods(), fn {method, _} -> method in on end),
      transfer_accounts: Zahlungs.TransferAccounts.list(active_only: true)
    )
  end

  defp shown_label(nil), do: nil
  defp shown_label(account), do: Zahlungs.TransferAccounts.label(account)

  # The account a transfer goes to: the one picked in the form, or the lone
  # active one.
  defp transfer_account(%{form: form, transfer_accounts: accounts}) do
    picked = form["transfer_account_id"]

    Enum.find(accounts, &("#{&1.id}" == picked)) ||
      case accounts do
        [account] -> account
        _ -> nil
      end
  end

  defp payment_label("qris"), do: "QRIS"
  defp payment_label("card"), do: "kartu"
  defp payment_label("transfer"), do: "transfer"
  defp payment_label(other), do: other

  # The price on screen goes along, so a price changed meanwhile is refused.
  defp quoted(form, %{assigns: %{preview: %{price: price}}}),
    do: Map.put(form, "expected_price", Decimal.to_string(price))

  defp quoted(form, _socket), do: form

  # Reloads the product so the screen shows what it costs now.
  # What was checked with the provider carries the old price: check it again.
  defp price_changed(%{assigns: %{inquiry: %Services.Inquiry{}}} = socket, product) do
    socket = load_products(socket)
    fresh = Enum.find(socket.assigns.products, &same_product?(&1, product))
    check = if Product.bill?(product), do: "Cek tagihan", else: "Cek pelanggan"

    socket
    |> assign(selected: fresh, inquiry: nil, preview: nil)
    |> put_flash(:error, "Harga #{product.name} berubah. #{check} lagi untuk harga barunya.")
  end

  defp price_changed(socket, product) do
    socket = load_products(socket)
    fresh = Enum.find(socket.assigns.products, &same_product?(&1, product))
    socket = socket |> assign(:selected, fresh) |> preview()

    message =
      case socket.assigns.preview do
        %{price: price} ->
          "Harga #{product.name} berubah menjadi #{format_price(price)}. Sampaikan ke pelanggan, lalu catat lagi."

        nil ->
          "Harga #{product.name} berubah. Pilih produknya lagi."
      end

    put_flash(socket, :error, message)
  end

  # A central product has another id once its first sale gave it a row.
  defp same_product?(nil, _product), do: false

  defp same_product?(%{central_product_id: id}, %{central_product_id: id}) when id != nil,
    do: true

  defp same_product?(one, other), do: one.id == other.id

  defp after_marking({:ok, transaction}, socket, message) do
    {:noreply, socket |> put_flash(:info, message.(transaction)) |> load_transactions()}
  end

  defp after_marking({:error, reason}, socket, _message) do
    {:noreply, socket |> put_flash(:error, error_message(reason)) |> load_transactions()}
  end

  defp shift_scope(socket), do: %{socket.assigns.current_scope | store: socket.assigns.store}

  # A transaction of the shift's store only; another store's raises (404).
  defp transaction!(socket, id), do: Services.get_transaction!(shift_scope(socket), id)

  defp load_products(%{assigns: %{sellable: false}} = socket),
    do: assign(socket, products: [], default?: false)

  defp load_products(socket) do
    products =
      [category: socket.assigns.category, active: true]
      |> Services.list_products()
      |> Enum.sort_by(&tile_order/1)

    # With a default margin an empty list isn't for want of an admin's margin.
    default? =
      socket.assigns.selling.source == "central" and CentralServices.default_margin() != nil

    assign(socket, products: products, default?: default?)
  end

  # Tiles by brand as the chips go (no brand last), then the cheapest first
  # (the cost follows the nominal), then the name.
  defp tile_order(product) do
    brand = Enum.find_index(Brand.keys(), &(&1 == product.operator)) || length(Brand.keys())
    {brand, Decimal.to_float(product.cost || Decimal.new(0)), product.name, product.id}
  end

  defp load_transactions(%{assigns: %{shift: nil}} = socket),
    do: assign(socket, processing: [], history: [], refunds: [], commission: nil)

  defp load_transactions(socket) do
    {processing, history} =
      socket.assigns.shift
      |> Services.list_shift_transactions()
      |> Enum.split_with(&(&1.status == "processing"))

    assign(socket,
      processing: processing,
      history: history,
      refunds: Services.list_refunds_due(shift_scope(socket)),
      commission: shift_commission(socket)
    )
  end

  # Only a cashier earns commission; an admin serving at the counter sees none.
  defp shift_commission(%{assigns: %{current_user: %{role: "cashier"}, shift: shift}}),
    do: Services.shift_commission(shift)

  defp shift_commission(_socket), do: nil

  # The price of the selected service — from the inquiry for an api bill, with
  # the bill typed in for a manual one — and the change for the cash entered.
  defp preview(%{assigns: %{selected: nil}} = socket), do: assign(socket, :preview, nil)

  defp preview(%{assigns: %{inquiry: %Services.Inquiry{} = inquiry, form: form}} = socket) do
    %{price: price} = Services.inquiry_price(inquiry)
    assign(socket, :preview, %{price: price, change: change(form, price)})
  end

  defp preview(%{assigns: %{selected: product, form: form}} = socket) do
    case Services.price_for(product, form["bill_amount"]) do
      {:ok, %{price: price}} ->
        assign(socket, :preview, %{price: price, change: change(form, price)})

      {:error, _} ->
        assign(socket, :preview, nil)
    end
  end

  defp change(%{"payment_method" => "cash", "amount_paid" => paid}, price) when paid != "" do
    difference = Decimal.sub(Decimal.new(paid), price)
    if Decimal.negative?(difference), do: nil, else: difference
  end

  defp change(_form, _price), do: nil

  # Amounts arrive as typed ("245.000", "245.000,00"); fields not in this
  # submit keep what the form had.
  defp clean(params, form) do
    Map.merge(form, Map.take(params, Map.keys(@blank_form)))
    |> Map.update!("bill_amount", &AmountInput.parse/1)
    |> Map.update!("amount_paid", &AmountInput.parse/1)
  end

  defp digits(value) when is_binary(value), do: String.replace(value, ~r/[\s\-\.\+]/, "")
  defp digits(_value), do: ""

  @doc """
  A token or serial number to read out: the token alone out of SBI's whole
  answer, digits only in groups of four; an SN as it came.
  """
  def token_text(answer) do
    token =
      case Services.TokenAnswer.parse(answer) do
        %{token: token} -> token
        nil -> answer
      end

    if token =~ ~r/^\d{12,}$/, do: group_digits(token), else: token
  end

  @doc "A number in groups of four from the left, to read out: `0812 3456 7890`."
  def group_digits(number) when is_binary(number) do
    number
    |> String.graphemes()
    |> Enum.chunk_every(4)
    |> Enum.map_join(" ", &Enum.join/1)
  end

  defp not_sellable,
    do: "Layanan belum aktif di toko ini. Minta admin menghubungi pengelola Zahlungs."

  defp error_message(:payment_method_off),
    do: "Metode pembayaran ini tidak aktif. Pilih yang lain."

  defp error_message(reason) when reason in @transfer_refusals,
    do: TransferRefusal.message(reason, [])

  defp error_message(:no_open_shift), do: "Buka shift dulu di Cashier."

  defp error_message(:no_deposit_account), do: not_sellable()

  defp error_message(:insufficient_balance), do: "Saldo tidak cukup, hubungi admin."
  defp error_message(:central), do: "Hubungi pengelola Zahlungs."
  defp error_message(:product_unavailable), do: "Produk ini sudah tidak tersedia."
  defp error_message(:bill_required), do: "Isi nominal tagihan."
  defp error_message(:invalid_months), do: "Jumlah bulan harus 1–12."
  defp error_message(:insufficient_payment), do: "Uang diterima kurang dari harga."
  defp error_message(:not_processing), do: "Transaksi ini sudah ditandai."

  defp error_message(:forbidden),
    do: "Hanya kasir yang mencatat atau admin yang bisa menandai."

  defp error_message(:not_found), do: "ID pelanggan tidak ditemukan."
  defp error_message(:already_paid), do: "Tagihan ini sudah lunas."
  defp error_message(:unavailable), do: "Penyedia tidak tersedia, coba lagi."
  defp error_message({:rejected, message}), do: message

  defp error_message(:inquiry_expired),
    do: "Hasil cek tagihan sudah tidak berlaku. Cek tagihan lagi."

  defp error_message(:no_provider_code),
    do: "Produk ini belum punya kode vendor. Minta admin melengkapinya."

  defp error_message(:not_api), do: "Akun deposit toko ini mode manual."
  defp error_message(:not_manual), do: "Transaksi ini diselesaikan oleh penyedia."
  defp error_message(:not_refundable), do: "Pengembalian ini sudah dicatat."

  defp error_message(:in_review),
    do: "Transaksi ini sedang ditinjau. Jangan kembalikan uang dulu."

  defp error_message(:other_store), do: "Transaksi ini milik toko lain."

  defp error_message(%Ecto.Changeset{} = changeset) do
    cond do
      changeset.errors[:customer_ref] -> "Nomor tujuan harus 6–20 angka."
      changeset.errors[:failure_reason] -> "Isi alasan gagal."
      changeset.errors[:token_sn] -> "Token / SN paling panjang 64 karakter."
      true -> "Periksa isian."
    end
  end

  defp error_message(_other), do: "Gagal. Coba lagi."

  defp category_label(category) do
    Enum.find_value(Services.categories(), category, fn {value, label} ->
      if value == category, do: label
    end)
  end

  defp tile_price(product) do
    case Services.price_for(product, nil) do
      {:ok, %{price: price}} -> format_price(price)
      {:error, :bill_required} -> "Tagihan + admin"
    end
  end

  # An api bill that asks has the cashier choose the months before the check.
  defp ask_months?(%{api: true, selected: %Product{category: "tagihan", ask_months: true}}),
    do: true

  defp ask_months?(_assigns), do: false

  # An api service the provider has left waiting may be marked by an admin; a
  # central one is the platform operator's to settle.
  defp by_hand?(%{source: "central"}, _user), do: false

  defp by_hand?(transaction, user),
    do: user.role == "admin" and Services.awaiting_too_long?(transaction)

  defp ask_operator?(transaction),
    do: transaction.source == "central" and Services.awaiting_too_long?(transaction)

  @doc "Who decides on a service waiting for review."
  def review_text(%{source: "central"}), do: "Perlu ditinjau — pengelola Zahlungs akan meninjau"
  def review_text(_transaction), do: "Perlu ditinjau — admin akan meninjau"

  defp time(transaction, store) do
    transaction.inserted_at |> Zahlungs.LocalTime.to_local(store) |> Calendar.strftime("%H:%M")
  end

  # On an api account, a bill and a token PLN are checked with the provider
  # before the money is taken.
  defp checked?(%{api: true, selected: %Product{category: "tagihan"}}), do: true

  defp checked?(%{api: true, selected: %Product{category: "token_pln", owner_check: check}}),
    do: check

  defp checked?(_assigns), do: false

  # What the bar at the bottom of a portrait screen offers for the product.
  defp bar_action(%{panel_open: true}), do: "Tutup"

  defp bar_action(%{api_bill: true, inquiry: nil, selected: %Product{} = product}),
    do: if(Product.bill?(product), do: "Cek tagihan", else: "Cek pelanggan")

  defp bar_action(_assigns), do: "Bayar"

  defp bar_price(%{price: price}, _product), do: format_price(price)
  defp bar_price(_preview, product), do: tile_price(product)

  # The shop's extra fee on an inquired bill: the price above the provider's total.
  defp extra_fee(%{price: price}, inquiry),
    do: Decimal.sub(price, inquiry.provider_total || inquiry.bill_amount)

  @impl true
  def render(assigns) do
    assigns = assign(assigns, api_bill: checked?(assigns), ask_months: ask_months?(assigns))

    ~H"""
    <div class="md3 -m-6 rounded-xl bg-surface p-4 text-on-surface">
    <div class="flex flex-wrap items-start justify-between gap-3">
      <div class="min-w-0">
        <h1 class="text-headline-sm">Layanan</h1>
        <p class="mt-1 text-body-md text-on-surface-variant">
          Pulsa, paket data, token PLN dan tagihan{if @store, do: " · #{@store.name}"}
        </p>
      </div>
      <.md_button variant="outlined" navigate={~p"/services/history"}>
        <:icon><.md_icon name="history" class="-ml-2 h-[18px] w-[18px]" /></:icon>
        Lihat semua riwayat
      </.md_button>
    </div>

    <.md_card :if={is_nil(@shift)} variant="outlined" class="mt-6">
      <p class="text-title-md">Belum ada shift</p>
      <p class="mt-1 text-body-md text-on-surface-variant">Buka shift dulu untuk mencatat layanan.</p>
      <.md_button navigate={~p"/cashier"} class="mt-4">Buka shift di Cashier</.md_button>
    </.md_card>

    <.md_card
      :if={@shift && not @sellable}
      class="mt-6 !bg-warning-container text-body-md text-on-warning-container"
    >
      {not_sellable()}
    </.md_card>

    <.md_card
      :if={@refunds != []}
      id="refunds-due"
      class="mt-6 !bg-error-container text-on-error-container"
    >
      <h3 class="text-title-sm">Perlu dikembalikan ({length(@refunds)})</h3>
      <div
        :for={tx <- @refunds}
        id={"refund-#{tx.id}"}
        class="mt-2 flex flex-wrap items-center justify-between gap-2 text-body-md"
      >
        <span>
          <span class="font-medium">{tx.product_name}</span>
          · {group_digits(tx.customer_ref)} · {refund_message(tx)}
          <span :if={tx.failure_reason || tx.provider_message} class="block text-body-sm">
            {tx.failure_reason || tx.provider_message}
          </span>
        </span>
        <.md_button
          variant="outlined"
          type="button"
          phx-click={JS.push("confirm_refund", value: %{transaction_id: tx.id})}
          phx-disable-with="Mencatat..."
        >
          Uang sudah dikembalikan
        </.md_button>
      </div>
    </.md_card>

    <div :if={@sellable} class="mt-6 grid gap-4 lg:grid-cols-5 md:landscape:grid-cols-5">
      <section class="min-w-0 lg:col-span-3 md:landscape:col-span-3">
        <div class="flex gap-2 overflow-x-auto pb-1 [scrollbar-width:none]">
          <.md_chip
            :for={{value, label} <- Services.categories()}
            selected={@category == value}
            phx-click="set_category"
            phx-value-category={value}
          >
            {label}
          </.md_chip>
        </div>

        <div :if={brand_category?(@category)} class="mt-3">
          <form id="brand-number" phx-change="change" phx-submit="change">
            <.md_text_field
              id="brand-number-input"
              name="service[customer_ref]"
              value={@form["customer_ref"]}
              label="Nomor tujuan"
              inputmode="numeric"
              placeholder="08xx xxxx xxxx"
              autocomplete="off"
            >
              <:trailing :if={@form["customer_ref"] != ""}>
                <button
                  type="button"
                  phx-click="clear_number"
                  class="md-state flex h-10 w-10 items-center justify-center rounded-full text-on-surface-variant"
                  aria-label="Hapus nomor"
                >
                  <.md_icon name="close" />
                </button>
              </:trailing>
            </.md_text_field>
            <p
              :if={@form["customer_ref"] != ""}
              id="brand-number-hint"
              class="mt-1 text-body-md text-on-surface-variant"
            >
              {number_hint(@form["customer_ref"], @brand, @brand_prefixes)}
            </p>
          </form>
          <div class="mt-2 flex flex-wrap gap-2" role="group" aria-label="Brand">
            <.md_chip
              selected={is_nil(@brand)}
              phx-click="set_brand"
              phx-value-brand=""
              class="!min-h-[36px] px-3 !text-label-md"
            >
              Semua
            </.md_chip>
            <.md_chip
              :for={{label, key} <- brand_chips(@products, @brand)}
              selected={@brand == key}
              phx-click="set_brand"
              phx-value-brand={key}
              class="!min-h-[36px] px-3 !text-label-md"
            >
              {label}
            </.md_chip>
          </div>
        </div>

        <.md_card
          :if={brand_fallback?(@products, @brand) and shown_products(@products, @brand) != []}
          class="mt-3 !bg-warning-container !p-3 text-body-md text-on-warning-container"
        >
          Belum ada produk {Brand.label(@brand)}. Yang tampil produk tanpa brand.
          <.md_button variant="text" type="button" phx-click="set_brand" phx-value-brand="">
            Tampilkan semua
          </.md_button>
        </.md_card>

        <div class="mt-3 grid grid-cols-2 gap-2 sm:grid-cols-3">
          <button
            :for={product <- shown_products(@products, @brand)}
            type="button"
            aria-pressed={to_string(same_product?(@selected, product))}
            phx-click={JS.push("select", value: %{id: product.id})}
            class={[
              "md-state min-h-[88px] rounded-md3-md p-3 text-left",
              (same_product?(@selected, product) &&
                 "bg-secondary-container text-on-secondary-container") ||
                "bg-surface-container-low"
            ]}
          >
            <span class="line-clamp-2 block text-title-sm">{product.name}</span>
            <span class="mt-1 block text-label-lg text-primary">{tile_price(product)}</span>
          </button>
        </div>
        <p :if={@products == []} class="mt-3 text-body-md text-on-surface-variant">
          <%= if @default? do %>
            Belum ada produk {category_label(@category)} yang dijual.
          <% else %>
            Belum ada produk {category_label(@category)}. Admin mengatur untungnya di menu Produk layanan.
          <% end %>
        </p>
        <p
          :if={@products != [] and shown_products(@products, @brand) == []}
          class="mt-3 text-body-md text-on-surface-variant"
        >
          Belum ada produk {Brand.label(if(@brand != "other", do: @brand))}.
          <.md_button variant="text" type="button" phx-click="set_brand" phx-value-brand="">
            Tampilkan semua
          </.md_button>
        </p>
      </section>

      <.md_sheet
        id="service-sheet"
        open={@panel_open}
        on_close="toggle_panel"
        class="lg:col-span-2 md:landscape:col-span-2"
      >
        <section
          id="service-panel"
          class="rounded-md3-lg bg-surface-container-lowest p-4 lg:sticky lg:top-20 md:landscape:sticky md:landscape:top-20"
        >
          <div :if={@selected} class="mb-2 flex justify-end lg:hidden md:landscape:hidden">
            <.md_button variant="text" type="button" phx-click="toggle_panel">
              <:icon><.md_icon name="close" class="h-[18px] w-[18px]" /></:icon>
              Tutup
            </.md_button>
          </div>
          <div
            :if={is_nil(@selected)}
            id="service-panel-empty"
            class="flex min-h-[16rem] flex-col items-center justify-center gap-2 text-center"
          >
            <span class="flex h-12 w-12 items-center justify-center rounded-full bg-secondary-container text-on-secondary-container">
              <.md_icon name="receipt" />
            </span>
            <p class="text-title-sm">Belum ada produk dipilih</p>
            <p class="max-w-[16rem] text-body-md text-on-surface-variant">
              {if brand_category?(@category),
                do: "Isi nomor tujuan, lalu pilih produk.",
                else: "Pilih produk di kiri."}
            </p>
          </div>

          <%!-- An api bill or token: check it with the provider first. --%>
          <form :if={@api_bill} phx-change="change" phx-submit="inquire" class="space-y-3">
            <p class="text-title-md">{@selected.name}</p>
            <.md_text_field
              name="service[customer_ref]"
              value={@form["customer_ref"]}
              label={if Product.bill?(@selected), do: "ID pelanggan", else: "Nomor meter / ID pelanggan"}
              inputmode="numeric"
              autocomplete="off"
              required
            />
            <.md_text_field
              :if={@ask_months}
              type="select"
              name="service[months]"
              value={@form["months"]}
              label="Jumlah bulan"
              options={Enum.map(1..12, &{to_string(&1), to_string(&1)})}
            />
            <.md_button type="submit" phx-disable-with="Mengecek..." class="w-full">
              {if Product.bill?(@selected), do: "Cek tagihan", else: "Cek pelanggan"}
            </.md_button>
          </form>

          <.md_card :if={@api_bill && @inquiry} id="inquiry" class="mt-4 text-body-md">
            <p class="text-title-sm">{@inquiry.customer_name}</p>
            <p class="text-on-surface-variant">
              {group_digits(@inquiry.customer_ref)}<span :if={@inquiry.period}> · {@inquiry.period}</span><span :if={@inquiry.kind == "bill"}> · {@inquiry.sheets} bulan</span><span :if={@inquiry.details}> · {@inquiry.details}</span>
            </p>
            <div :if={@inquiry.kind == "bill"}>
              <div class="mt-2 flex justify-between">
                <span>Tagihan</span><span>{format_price(@inquiry.bill_amount)}</span>
              </div>
              <div :if={@inquiry.source == "central"} class="flex justify-between">
                <span>Biaya admin</span>
                <span>{format_price(extra_fee(@preview, @inquiry))}</span>
              </div>
              <div :if={@inquiry.source != "central"} class="flex justify-between">
                <span>Admin penyedia</span>
                <span>{format_price(@inquiry.provider_admin || Decimal.new(0))}</span>
              </div>
              <div :if={@inquiry.source != "central"} class="flex justify-between">
                <span>Tambahan toko</span>
                <span>{format_price(extra_fee(@preview, @inquiry))}</span>
              </div>
            </div>
            <div class="mt-1 flex justify-between text-title-md">
              <span>{if @inquiry.kind == "bill", do: "Total", else: "Harga"}</span>
              <span>{format_price(@preview.price)}</span>
            </div>
          </.md_card>

          <form
            :if={@selected && (not @api_bill or @inquiry)}
            phx-change="change"
            phx-submit="review"
            class={["space-y-3", @api_bill && "mt-4"]}
          >
            <div :if={not @api_bill} class="flex justify-between gap-2 text-title-md">
              <span>{@selected.name}</span>
              <span :if={@preview}>{format_price(@preview.price)}</span>
            </div>
            <p
              :if={
                brand_category?(@category) &&
                  brand_mismatch(@selected, @form["customer_ref"], @brand, @brand_prefixes)
              }
              id="brand-mismatch"
              role="alert"
              class="rounded-md3-sm bg-error-container px-3 py-2 text-body-md font-medium text-on-error-container"
            >
              {brand_mismatch(@selected, @form["customer_ref"], @brand, @brand_prefixes)}
            </p>

            <.md_text_field
              :if={not @api && Product.bill?(@selected)}
              name="service[bill_amount]"
              value={@form["bill_amount"]}
              label="Nominal tagihan"
              inputmode="numeric"
              autocomplete="off"
            />

            <div :if={not @api_bill}>
              <.md_text_field
                :if={not brand_category?(@category)}
                name="service[customer_ref]"
                value={@form["customer_ref"]}
                label="Nomor tujuan"
                inputmode="numeric"
                autocomplete="off"
                required
              />
              <p
                :if={@form["customer_ref"] != ""}
                class="mt-3 rounded-md3-md bg-surface-container-high py-2 text-center text-headline-sm tracking-wide"
              >
                {group_digits(digits(@form["customer_ref"]))}
              </p>
            </div>

            <div :if={length(@methods) > 1}>
              <p class="mb-1 text-body-sm text-on-surface-variant">Cara bayar</p>
              <.md_segmented
                name="service[payment_method]"
                value={@form["payment_method"]}
                options={@methods}
              />
            </div>

            <div :if={@form["payment_method"] == "transfer"} id="service-transfer-account">
              <p :if={length(@transfer_accounts) == 1} class="text-body-md">
                Ke {Zahlungs.TransferAccounts.label(hd(@transfer_accounts))}
              </p>
              <.md_text_field
                :if={length(@transfer_accounts) > 1}
                type="select"
                name="service[transfer_account_id]"
                value={@form["transfer_account_id"]}
                label="Rekening tujuan"
                prompt="Pilih rekening"
                options={for a <- @transfer_accounts, do: {Zahlungs.TransferAccounts.label(a), a.id}}
              />
            </div>

            <.md_text_field
              :if={@form["payment_method"] == "cash"}
              name="service[amount_paid]"
              value={@form["amount_paid"]}
              label="Uang diterima"
              inputmode="numeric"
              autocomplete="off"
            />
            <div :if={@preview && @preview.change} class="flex justify-between text-title-sm">
              <span>Kembalian</span>
              <span>{format_price(@preview.change)}</span>
            </div>

            <.md_button type="submit" phx-disable-with="Memeriksa..." class="!h-14 w-full">
              {if @api, do: "Bayar", else: "Catat dan terima uang"}
            </.md_button>
          </form>
        </section>
      </.md_sheet>

      <%!-- Portrait only: the product at a glance, pinned to the bottom of the screen. --%>
      <div
        id="service-bar"
        class="cart-bar !min-h-[80px] !border-t-0 !bg-surface-container shadow-elev-2 lg:hidden md:landscape:hidden"
      >
        <div class="min-w-0 flex-1">
          <p :if={is_nil(@selected)} class="text-body-md text-on-surface-variant">Pilih produk</p>
          <p :if={@selected} class="truncate text-body-sm text-on-surface-variant">{@selected.name}</p>
          <p :if={@selected} class="truncate text-title-lg">{bar_price(@preview, @selected)}</p>
        </div>
        <.md_button
          id="service-bar-open"
          type="button"
          phx-click="toggle_panel"
          disabled={is_nil(@selected)}
        >
          {bar_action(assigns)}
        </.md_button>
      </div>
    </div>


    <section :if={@shift} class="mt-6">
      <h3 class="text-title-md">Sedang diproses ({length(@processing)})</h3>
      <p :if={@processing == []} class="mt-2 text-body-md text-on-surface-variant">Tidak ada.</p>
      <.md_card
        :for={tx <- @processing}
        id={"processing-#{tx.id}"}
        variant="outlined"
        class="mt-2 !p-3"
      >
        <p class="text-body-md">
          <span class="font-medium">{tx.product_name}</span>
          · {group_digits(tx.customer_ref)} · {format_price(tx.price)} · {time(tx, @store)}
        </p>

        <div
          :if={tx.channel == "api"}
          class="mt-2 flex flex-wrap items-center justify-between gap-2 text-body-md"
        >
          <span class="text-warning">
            Menunggu penyedia
            <span :if={tx.provider_message} class="block text-body-sm text-on-surface-variant">
              {tx.provider_message}
            </span>
          </span>
          <.md_button
            variant="tonal"
            type="button"
            phx-click={JS.push("check_status", value: %{transaction_id: tx.id})}
            phx-disable-with="Mengecek..."
          >
            Cek status
          </.md_button>
        </div>

        <p :if={ask_operator?(tx)} class="mt-2 text-body-sm text-warning">
          Belum ada jawaban penyedia lebih dari 10 menit. Hubungi pengelola Zahlungs.
        </p>
        <p :if={by_hand?(tx, @current_user)} class="mt-2 text-body-sm text-warning">
          Belum ada jawaban penyedia lebih dari 10 menit. Periksa di aplikasi penyedia, lalu tandai.
        </p>

        <div :if={tx.channel != "api" or by_hand?(tx, @current_user)}>
          <form phx-submit="mark_success" class="mt-2 flex items-end gap-2">
            <input type="hidden" name="transaction_id" value={tx.id} />
            <div class="min-w-0 flex-1">
              <.md_text_field
                name="token_sn"
                placeholder="Token / SN (opsional)"
                maxlength="64"
                autocomplete="off"
              />
            </div>
            <.md_button variant="tonal" type="submit">Berhasil</.md_button>
          </form>
          <form phx-submit="mark_failed" class="mt-2 flex items-end gap-2">
            <input type="hidden" name="transaction_id" value={tx.id} />
            <div class="min-w-0 flex-1">
              <.md_text_field
                name="reason"
                placeholder="Alasan gagal"
                maxlength="255"
                autocomplete="off"
                required
              />
            </div>
            <.md_button variant="outlined" type="submit" class="!text-error">Gagal</.md_button>
          </form>
        </div>
      </.md_card>
    </section>

    <p :if={@commission} id="shift-commission" class="mt-6 text-body-md text-on-surface-variant">
      Komisi shift ini: <strong class="text-primary">{format_money(@commission)}</strong>
      <.md_button variant="text" navigate={~p"/commissions"} class="ml-1">Komisi saya</.md_button>
    </p>

    <section :if={@history != []} class="mt-6">
      <h3 class="text-title-md">Riwayat shift ini</h3>
      <div
        :for={tx <- @history}
        id={"history-#{tx.id}"}
        class="mt-2 flex items-center gap-3 rounded-md3-md bg-surface-container-low px-4 py-3 text-body-md"
      >
        <span class="min-w-0 flex-1">
          <span class="flex min-w-0 items-center font-medium">
            <span class="truncate">{tx.product_name} · {group_digits(tx.customer_ref)}</span>
            <.md_copy_button value={tx.customer_ref} class="ml-1" />
          </span>
          <span :if={tx.token_sn} class="block break-words text-body-sm text-on-surface-variant">
            Token / SN: {token_text(tx.token_sn)}
          </span>
          <span :if={tx.review_reason} class="block text-body-sm font-medium text-warning">
            {review_text(tx)}
          </span>
          <span
            :if={tx.failure_reason || tx.provider_message}
            class="block text-body-sm text-on-surface-variant"
          >
            {tx.failure_reason || tx.provider_message}
          </span>
          <.link
            :if={tx.status == "success"}
            href={~p"/services/#{tx.id}/receipt"}
            target="_blank"
            class="text-body-sm text-primary hover:underline"
          >
            Cetak struk
          </.link>
        </span>
        <span class="text-right">
          <span class="block text-title-sm">{format_price(tx.price)}</span>
          <ServiceCorrection.status_badge status={tx.status} />
        </span>
      </div>
    </section>

    <.md_dialog :if={@confirming} id="confirm-service" show on_cancel={JS.push("cancel_record")}>
      <:title>Konfirmasi pembayaran</:title>
      <p class="mt-1 text-body-md text-on-surface-variant">
        Periksa nomor dan produk sebelum melanjutkan.
      </p>

      <p
        :if={
          brand_category?(@category) &&
            brand_mismatch(@selected, @form["customer_ref"], @brand, @brand_prefixes)
        }
        role="alert"
        class="mt-3 rounded-md3-sm bg-error-container px-3 py-2 text-body-md font-medium text-on-error-container"
      >
        {brand_mismatch(@selected, @form["customer_ref"], @brand, @brand_prefixes)}
      </p>

      <p class="mt-3 rounded-md3-md bg-surface-container-highest py-3 text-center text-headline-sm tracking-wide">
        {group_digits(digits(@form["customer_ref"]))}
      </p>
      <p :if={@inquiry} class="mt-2 text-center text-body-md text-on-surface-variant">
        <span class="font-medium text-on-surface">{@inquiry.customer_name}</span><span :if={@inquiry.period}> · {@inquiry.period}</span><span :if={@inquiry.kind == "bill"}> · {@inquiry.sheets} bulan</span><span :if={@inquiry.details}> · {@inquiry.details}</span>
      </p>

      <dl class="mt-4 space-y-1 text-body-md">
        <div class="flex justify-between gap-4">
          <dt class="text-on-surface-variant">Produk</dt>
          <dd class="text-right font-medium">{@selected.name}</dd>
        </div>
        <div :if={is_nil(@inquiry) && Product.bill?(@selected)} class="flex justify-between gap-4">
          <dt class="text-on-surface-variant">Nominal tagihan</dt>
          <dd>{format_price(Decimal.new(@form["bill_amount"]))}</dd>
        </div>
        <div class="flex justify-between gap-4 text-title-md">
          <dt>Harga</dt>
          <dd>{format_price(@preview.price)}</dd>
        </div>
        <div class="flex justify-between gap-4">
          <dt class="text-on-surface-variant">Cara bayar</dt>
          <dd>{payment_method_label(@form["payment_method"])}</dd>
        </div>
        <div
          :if={@form["payment_method"] == "transfer" && @confirm_account}
          id="confirm-transfer"
          class="rounded-md3-md bg-surface-container px-3 py-2"
        >
          <p class="text-body-sm text-on-surface-variant">Transfer ke {@confirm_account.bank_name}</p>
          <p class="flex items-center gap-1 text-title-lg tabular-nums">
            {@confirm_account.account_number}
            <.md_copy_button value={@confirm_account.account_number} />
          </p>
          <p class="text-body-sm">a.n. {@confirm_account.account_holder}</p>
        </div>
        <div :if={@form["payment_method"] == "cash"} class="flex justify-between gap-4">
          <dt class="text-on-surface-variant">Uang diterima</dt>
          <dd>{format_price(Decimal.new(@form["amount_paid"]))}</dd>
        </div>
        <div :if={@preview.change} class="flex justify-between gap-4">
          <dt class="text-on-surface-variant">Kembalian</dt>
          <dd>{format_price(@preview.change)}</dd>
        </div>
      </dl>

      <%!-- Batal comes first: the popup focuses it, so a stray Enter pays nothing. --%>
      <:actions>
        <.md_button variant="text" type="button" phx-click="cancel_record">Batal</.md_button>
        <.md_button type="button" phx-click="confirm_record" phx-disable-with="Mencatat...">
          {if @api, do: "Ya, bayar", else: "Ya, catat"}
        </.md_button>
      </:actions>
    </.md_dialog>

    <%!-- Room for the bar, so the end of the page isn't hidden behind it. --%>
    <div :if={@sellable} class="h-24 lg:hidden md:landscape:hidden"></div>
    </div>
    """
  end
end
