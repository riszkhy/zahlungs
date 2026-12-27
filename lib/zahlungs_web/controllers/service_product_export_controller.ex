defmodule ZahlungsWeb.ServiceProductExportController do
  use ZahlungsWeb, :controller

  alias Zahlungs.{CentralServices, LocalTime, Services}
  alias Zahlungs.Services.{Brand, Product}
  alias ZahlungsWeb.Xlsx

  @header [
    "Nama",
    "Kategori",
    "Operator",
    "Kode produk vendor",
    "Modal",
    "Jenis margin",
    "Margin",
    "Harga jual",
    "Pembulatan",
    "Status",
    "Status vendor"
  ]

  @doc """
  The service products as an Excel file, filtered by `category` like the page.
  Admin only (router).
  """
  def show(conn, params) do
    category = params["category"] || ""

    rows = [category: category] |> Services.list_products() |> Enum.map(&row/1)

    today = LocalTime.today(conn.assigns.current_scope.store)
    filename = "produk-layanan-#{if category == "", do: "semua", else: category}-#{today}.xlsx"

    send_download(conn, {:binary, Xlsx.build("Produk layanan", header(conn), rows)},
      filename: filename,
      content_type: "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
    )
  end

  # On central services the cost is what the balance pays: harga usaha.
  defp header(conn) do
    if CentralServices.source(conn.assigns.current_user.organization_id) == "central",
      do: Enum.map(@header, &if(&1 == "Modal", do: "Harga usaha", else: &1)),
      else: @header
  end

  defp row(%Product{} = product) do
    [
      product.name,
      category_label(product.category),
      if(product.category in ~w(pulsa paket_data), do: Brand.label(product.operator)),
      product.provider_code,
      product.cost,
      margin_type(product),
      margin(product),
      price(product),
      product.price_rounding,
      if(product.active, do: "Aktif", else: "Nonaktif"),
      vendor_status(product.provider_status)
    ]
  end

  # On a linked bill the margin is the fee per month.
  defp margin(product),
    do: if(fee?(product), do: product.api_extra_fee, else: product.margin_value)

  defp margin_type(%{default_margin: true}), do: "Rupiah (bawaan)"

  defp margin_type(product),
    do: if(product.margin_type == "percent" and not fee?(product), do: "Persen", else: "Rupiah")

  defp fee?(product), do: product.central_product_id != nil and Product.bill?(product)

  # A bill's price depends on the bill, so it is left empty.
  defp price(product) do
    case Services.price_for(product, nil) do
      {:ok, %{price: price}} -> price
      {:error, _} -> nil
    end
  end

  defp category_label(category) do
    Enum.find_value(Services.categories(), category, fn {value, label} ->
      if value == category, do: label
    end)
  end

  defp vendor_status(nil), do: nil
  defp vendor_status("normal"), do: "Normal"
  defp vendor_status("gangguan"), do: "Gangguan"
  defp vendor_status("kosong"), do: "Kosong"
  defp vendor_status(other), do: other
end
