defmodule ZahlungsWeb.OptionGroupLive.Index do
  @moduledoc """
  Pilihan menu (`/products/options`, admin only): the option groups a coffee
  store's menu items are sold with, in the order the cashier sees them.
  """
  use ZahlungsWeb, :live_view

  import ZahlungsWeb.OptionGroupLive.Form, only: [option_group_form: 1]

  alias Zahlungs.{Catalog, MenuOptions}
  alias Zahlungs.MenuOptions.Group
  alias ZahlungsWeb.OptionGroupLive.Form

  @impl true
  def mount(_params, _session, socket),
    do: {:ok, assign(socket, page_title: "Pilihan menu", form: nil, menus: [], deleting: nil)}

  @impl true
  def handle_params(params, _url, socket),
    do: {:noreply, open(socket, socket.assigns.live_action, params)}

  defp open(socket, :index, _params),
    do: assign(socket, form: nil, deleting: nil, groups: MenuOptions.list_groups())

  defp open(socket, :new, _params), do: open_form(socket, %Group{})
  defp open(socket, :edit, %{"id" => id}), do: open_form(socket, MenuOptions.get_group!(id))

  defp open_form(socket, group),
    do: assign(socket, form: Form.new(group), menus: menus(socket), deleting: nil, groups: [])

  # The menu items by category, as the form ticks them: `{name, id, products}`.
  defp menus(socket) do
    socket.assigns.current_scope
    |> Catalog.list_products(kind: "menu")
    |> Enum.group_by(&{(&1.category && &1.category.name) || "Tanpa kategori", &1.category_id})
    |> Enum.sort_by(fn {{name, id}, _} -> {is_nil(id), name} end)
    |> Enum.map(fn {{name, id}, products} -> {name, id, products} end)
  end

  @impl true
  def handle_event("change", %{"group" => params}, socket),
    do: {:noreply, update(socket, :form, &Form.typed(&1, params))}

  def handle_event("add_row", _params, socket),
    do: {:noreply, update(socket, :form, &Form.add_row/1)}

  def handle_event("remove_row", %{"key" => key}, socket),
    do: {:noreply, update(socket, :form, &Form.remove_row(&1, key))}

  def handle_event("move_row", %{"key" => key, "to" => to}, socket),
    do: {:noreply, update(socket, :form, &Form.move_row(&1, key, to))}

  def handle_event("tick_category", %{"id" => id}, socket) do
    ids = for {_name, ^id, products} <- socket.assigns.menus, product <- products, do: product.id
    {:noreply, update(socket, :form, &Form.tick(&1, ids))}
  end

  def handle_event("save", params, socket) do
    form = Form.typed(socket.assigns.form, params["group"] || %{})

    with {:ok, attrs} <- Form.attrs(form),
         {:ok, _group} <- MenuOptions.save_group(socket.assigns.current_user, form.group, attrs) do
      {:noreply,
       socket
       |> put_flash(:info, "Grup pilihan disimpan.")
       |> push_patch(to: ~p"/products/options")}
    else
      {:error, %Form{} = form} ->
        {:noreply, assign(socket, :form, form)}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, :form, Form.refused(form, changeset))}

      {:error, reason} ->
        {:noreply, socket |> assign(:form, form) |> refused(reason)}
    end
  end

  def handle_event("set_available", %{"id" => id, "available" => available}, socket) do
    socket.assigns.current_user
    |> MenuOptions.set_available(id, available == true)
    |> done(socket)
  end

  def handle_event("move_group", %{"id" => id, "to" => to}, socket) do
    socket.assigns.current_user
    |> MenuOptions.move_group(id, if(to == "up", do: :up, else: :down))
    |> done(socket)
  end

  def handle_event("ask_delete", %{"id" => id}, socket),
    do: {:noreply, assign(socket, :deleting, Enum.find(socket.assigns.groups, &(&1.id == id)))}

  def handle_event("cancel_delete", _params, socket),
    do: {:noreply, assign(socket, :deleting, nil)}

  # Not asking (any more): a second click on the way.
  def handle_event("confirm_delete", _params, %{assigns: %{deleting: nil}} = socket),
    do: {:noreply, socket}

  def handle_event("confirm_delete", _params, socket) do
    socket.assigns.current_user
    |> MenuOptions.delete_group(socket.assigns.deleting.id)
    |> done(assign(socket, :deleting, nil))
  end

  defp done(:ok, socket), do: {:noreply, assign(socket, :groups, MenuOptions.list_groups())}

  defp done({:error, reason}, socket),
    do: {:noreply, socket |> refused(reason) |> assign(:groups, MenuOptions.list_groups())}

  defp refused(socket, :not_admin),
    do: put_flash(socket, :error, "Hanya admin yang bisa mengubah pilihan menu.")

  defp refused(socket, :not_found), do: put_flash(socket, :error, "Grup ini sudah dihapus.")

  defp kind_label(kind),
    do: Enum.find_value(Group.kinds(), fn {label, k} -> k == kind && label end)

  defp title(%Form{group: %{id: nil}}), do: "Grup pilihan baru"
  defp title(%Form{group: group}), do: "Ubah #{group.name}"

  @impl true
  def render(assigns) do
    ~H"""
    <div class="md3 -m-6 rounded-xl bg-surface p-4 text-on-surface sm:p-6">
      <%= if @form do %>
        <h1 class="text-title-lg">{title(@form)}</h1>
        <.option_group_form form={@form} menus={@menus} />
      <% else %>
        <div class="flex flex-wrap items-center gap-2">
          <h1 class="flex-1 text-title-lg">Pilihan menu</h1>
          <.md_button variant="text" navigate={~p"/products"}>Produk</.md_button>
          <.md_button type="button" phx-click={JS.patch(~p"/products/options/new")}>Grup baru</.md_button>
        </div>
        <p class="mt-1 max-w-2xl text-body-md text-on-surface-variant">
          Ukuran, level gula, dan tambahan yang dipilih kasir saat menjual menu. Urutannya sama
          dengan yang dilihat kasir.
        </p>

        <p :if={@groups == []} class="mt-6 text-body-md text-on-surface-variant">
          Belum ada grup pilihan. Buat "Ukuran" lebih dulu, lalu pasang ke menu Anda.
        </p>

        <div class="mt-4 grid max-w-4xl gap-4">
          <.md_card :for={group <- @groups} id={"group-#{group.id}"} variant="outlined" class="p-4">
            <div class="flex flex-wrap items-center gap-x-3">
              <h2 class="text-title-md">{group.name}</h2>
              <p class="flex-1 text-body-sm text-on-surface-variant">
                {kind_label(group.kind)} · {group.menu_count} menu
              </p>
              <div class="-mx-3 flex w-full justify-between sm:mx-0 sm:w-auto">
              <.md_button
                variant="text"
                type="button"
                phx-click={JS.push("move_group", value: %{id: group.id, to: "up"})}
                aria-label={"Naikkan #{group.name}"}
              >
                Naik
              </.md_button>
              <.md_button
                variant="text"
                type="button"
                phx-click={JS.push("move_group", value: %{id: group.id, to: "down"})}
                aria-label={"Turunkan #{group.name}"}
              >
                Turun
              </.md_button>
              <.md_button
                variant="text"
                type="button"
                phx-click={JS.patch(~p"/products/options/#{group.id}/edit")}
                aria-label={"Ubah #{group.name}"}
              >
                Ubah
              </.md_button>
              <.md_button
                variant="text"
                type="button"
                phx-click={JS.push("ask_delete", value: %{id: group.id})}
                aria-label={"Hapus #{group.name}"}
                class="!text-error"
              >
                Hapus
              </.md_button>
              </div>
            </div>
            <ul class="mt-2 divide-y divide-outline-variant">
              <li :for={option <- group.options} class="flex min-h-[48px] items-center gap-3 text-body-md">
                <span class={["min-w-0 flex-1", !option.available && "text-on-surface-variant"]}>
                  {option.name}
                  <span :if={Decimal.gt?(option.price, 0)}>+{format_price(option.price)}</span>
                  <.md_badge :if={option.preselected}>Bawaan</.md_badge>
                  <.md_badge :if={!option.available} tone="error">Habis</.md_badge>
                </span>
                <.md_button
                  variant="text"
                  type="button"
                  phx-click={JS.push("set_available", value: %{id: option.id, available: !option.available})}
                  aria-label={
                    if option.available, do: "Tandai #{option.name} habis", else: "#{option.name} tersedia lagi"
                  }
                >
                  {if option.available, do: "Tandai habis", else: "Tersedia lagi"}
                </.md_button>
              </li>
            </ul>
          </.md_card>
        </div>

        <.md_dialog :if={@deleting} id="delete-group" show on_cancel={JS.push("cancel_delete")}>
          <:title>Hapus {@deleting.name}?</:title>
          <p class="mt-2 text-body-md text-on-surface-variant">
            <%= if @deleting.menu_count > 0 do %>
              Grup ini dipasang di {@deleting.menu_count} menu. Kasir tidak akan ditanya {@deleting.name} lagi.
            <% else %>
              Grup ini belum dipasang di menu mana pun.
            <% end %>
            Penjualan yang sudah tercatat tidak berubah.
          </p>
          <:actions>
            <.md_button variant="text" type="button" phx-click="cancel_delete">Batal</.md_button>
            <.md_button variant="danger" type="button" phx-click="confirm_delete">Hapus</.md_button>
          </:actions>
        </.md_dialog>
      <% end %>
    </div>
    """
  end
end
