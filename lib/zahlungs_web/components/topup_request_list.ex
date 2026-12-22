defmodule ZahlungsWeb.TopupRequestList do
  @moduledoc """
  An organization's top-up requests, as its admin (`ServiceWalletLive`) and
  the platform operator (`PlatformLive.Balances`) see them, a page at a time.
  """
  use ZahlungsWeb, :html

  alias Zahlungs.TopupRequests
  alias ZahlungsWeb.ServiceWalletEntries

  @per_page 25

  @doc "Assigns `requests_page` (kept within what there is), `requests_total` and `requests`."
  def assign_requests(socket, organization_id, page) do
    total = TopupRequests.count_for(organization_id)
    page = ServiceWalletEntries.clamp_page(page, total, @per_page)

    assign(socket,
      requests_total: total,
      requests_page: page,
      requests:
        TopupRequests.list_for(organization_id,
          limit: @per_page,
          offset: (page - 1) * @per_page
        )
    )
  end

  @doc """
  The requests, newest first, with their pagination (event `requests_page`).
  `proof_path` gives the address of a request's proof; the `action` slot holds
  the buttons of a waiting one.
  """
  attr :requests, :list, required: true
  attr :page, :integer, required: true
  attr :total, :integer, required: true
  attr :proof_path, :any, required: true, doc: "a function of the request"
  attr :store, :any, default: nil, doc: "the store whose clock is used; nil = the default zone"

  slot :action

  def requests(assigns) do
    assigns = assign(assigns, :per_page, @per_page)

    ~H"""
    <ul
      id="topup-requests"
      class="mt-2 divide-y divide-outline-variant rounded-md3-lg bg-surface-container-lowest"
    >
      <li :for={request <- @requests} id={"request-#{request.id}"} class="px-4 py-3">
        <div class="flex flex-wrap items-start justify-between gap-x-4 gap-y-1">
          <div class="min-w-0">
            <p class="text-title-sm tabular-nums">{format_price(request.amount)}</p>
            <p class="text-body-sm text-on-surface-variant">{time(request.inserted_at, @store)}</p>
            <p :if={request.note} class="break-words text-body-sm text-on-surface-variant">
              {request.note}
            </p>
          </div>
          <.md_badge tone={tone(request.status)}>{status(request)}</.md_badge>
        </div>
        <p
          :if={request.status in ~w(approved rejected)}
          class="mt-1 break-words text-body-sm text-on-surface-variant"
        >
          {decision(request, @store)}
        </p>
        <div class="-ml-3 mt-1 flex flex-wrap">
          <.md_button variant="text" href={@proof_path.(request)} target="_blank" rel="noopener">
            Lihat bukti
          </.md_button>
          {if request.status == "pending", do: render_slot(@action, request)}
        </div>
      </li>
    </ul>
    <.pagination
      page={@page}
      per_page={@per_page}
      total={@total}
      noun="pengajuan"
      event="requests_page"
    />
    """
  end

  @doc "A time as both pages show it."
  def time(at, store \\ nil) do
    at |> Zahlungs.LocalTime.to_local(store) |> Calendar.strftime("%d %b %Y %H:%M")
  end

  # The amount is named when it isn't the one asked for.
  defp status(%{status: "approved", entry: %{amount: added}, amount: asked}) do
    if Decimal.equal?(added, asked), do: "Disetujui", else: "Disetujui #{format_price(added)}"
  end

  defp status(%{status: "approved"}), do: "Disetujui"
  defp status(%{status: "pending"}), do: "Menunggu"
  defp status(%{status: "rejected"}), do: "Ditolak"
  defp status(%{status: "cancelled"}), do: "Dibatalkan"

  defp tone("approved"), do: "success"
  defp tone("pending"), do: "warning"
  defp tone("rejected"), do: "error"
  defp tone(_cancelled), do: "neutral"

  defp decision(request, store) do
    [request.decision_note, "Pengelola Zahlungs, #{time(request.decided_at, store)}"]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join(" · ")
  end
end
