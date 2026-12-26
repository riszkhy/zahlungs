defmodule ZahlungsWeb.ServiceWalletEntries do
  @moduledoc """
  The changes of an organization's service balance, as the platform operator
  (`PlatformLive.Balances`) and the organization's admin (`ServiceWalletLive`)
  see them, a page at a time.
  """
  use ZahlungsWeb, :html

  alias Zahlungs.ServiceWallets

  @per_page 25

  @doc "Assigns `page` (kept within what there is), `total` and its `entries`."
  def assign_page(socket, organization_id, page) do
    total = ServiceWallets.count_entries(organization_id)
    page = clamp_page(page, total, @per_page)
    offset = (page - 1) * @per_page

    assign(socket,
      total: total,
      page: page,
      entries: ServiceWallets.list_entries(organization_id, limit: @per_page, offset: offset)
    )
  end

  @doc "A page number as the client sends it, integer or text, kept within what there is."
  def clamp_page(page, total, per_page),
    do: page |> to_page() |> min(max(1, ceil(total / per_page)))

  defp to_page(page) when is_integer(page), do: max(1, page)

  defp to_page(page) when is_binary(page) do
    case Integer.parse(page) do
      {n, ""} -> max(1, n)
      _ -> 1
    end
  end

  defp to_page(_page), do: 1

  @doc """
  The entries, newest first, with their pagination (event `page`). Who recorded
  one is shown by email only with `show_recorder`.
  """
  attr :entries, :list, required: true
  attr :page, :integer, required: true
  attr :total, :integer, required: true
  attr :store, :any, default: nil, doc: "the store whose clock is used; nil = the default zone"
  attr :show_recorder, :boolean, default: false

  def entries(assigns) do
    assigns = assign(assigns, :per_page, @per_page)

    ~H"""
    <ul
      :if={@entries != []}
      id="wallet-entries"
      class="mt-2 divide-y divide-outline-variant rounded-md3-lg bg-surface-container-lowest"
    >
      <li :for={entry <- @entries} class="flex items-start justify-between gap-4 px-4 py-3">
        <span class="min-w-0">
          <span class="block text-title-sm">{kind_label(entry.kind)}</span>
          <span class="block text-body-sm text-on-surface-variant">{time(entry, @store)}</span>
          <span class="block break-words text-body-sm text-on-surface-variant">
            {details(entry, @show_recorder)}
          </span>
        </span>
        <span class="shrink-0 text-right tabular-nums">
          <span class={["block text-title-sm", Decimal.negative?(entry.amount) && "text-error"]}>
            {signed(entry.amount)}
          </span>
          <span class="block text-body-sm text-on-surface-variant">
            Saldo {format_price(entry.balance_after)}
          </span>
        </span>
      </li>
    </ul>
    <.pagination page={@page} per_page={@per_page} total={@total} noun="mutasi" />
    """
  end

  @doc "An amount with its sign: \"+Rp 1.000\", \"-Rp 1.000\"."
  def signed(amount) do
    if Decimal.positive?(amount), do: "+" <> format_price(amount), else: format_price(amount)
  end

  @doc "What a kind of entry is called."
  def kind_label("topup"), do: "Tambah saldo"
  def kind_label("correction"), do: "Koreksi"
  def kind_label("service"), do: "Layanan"
  def kind_label("service_return"), do: "Layanan gagal, saldo kembali"

  defp time(entry, store) do
    entry.inserted_at
    |> Zahlungs.LocalTime.to_local(store)
    |> Calendar.strftime("%d %b %Y %H:%M")
  end

  # A service's come by themselves: nobody recorded them.
  defp details(%{kind: kind} = entry, _show_recorder) when kind in ["service", "service_return"],
    do: entry.note

  defp details(entry, show_recorder) do
    [entry.note, "oleh " <> recorder(entry, show_recorder)]
    |> Enum.reject(&is_nil/1)
    |> Enum.join(" · ")
  end

  defp recorder(%{recorded_by: %{email: email}}, true), do: email
  defp recorder(_entry, _show_recorder), do: "Pengelola Zahlungs"
end
