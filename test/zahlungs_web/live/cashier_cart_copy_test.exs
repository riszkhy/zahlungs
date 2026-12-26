defmodule ZahlungsWeb.CashierCartCopyTest do
  @moduledoc """
  The copy of the cart a tablet keeps (`cart_saved`), and a cart sent twice.
  The hook that stores it is JavaScript, checked in the browser.
  """
  use ZahlungsWeb.ConnCase, async: true

  import Zahlungs.CatalogFixtures
  import Zahlungs.CustomersFixtures
  import Zahlungs.ShiftsFixtures
  import Zahlungs.StoresFixtures
  import ZahlungsWeb.LiveDriver

  alias Zahlungs.{Catalog, Sales}
  alias ZahlungsWeb.CashierLive

  setup do
    user = user_on_shift_fixture()
    product = product_fixture(price: Decimal.new("1000"), stock: 10)
    %{user: user, product: product, socket: mount_live(CashierLive, user)}
  end

  defp saved(socket), do: for({"cart_saved", copy} <- pushed_events(socket), do: copy)

  # The hook's first message, with an empty slot.
  defp hello(socket), do: event(socket, "restore_cart", %{"cart" => nil})

  defp pay(socket), do: socket |> event("review_checkout") |> event("confirm_checkout")

  describe "cart_saved" do
    test "nothing is sent before the hook said hello", ctx do
      assert saved(event(ctx.socket, "scan", %{"q" => ctx.product.sku})) == []
    end

    test "saying hello changes nothing", ctx do
      socket = hello(ctx.socket)
      assert socket.assigns.cart == []
      assert flash(socket, :info) == nil
      assert flash(socket, :error) == nil
    end

    test "every change sends ids, quantities, amounts and the prices seen", ctx do
      socket = ctx.socket |> hello() |> event("scan", %{"q" => ctx.product.sku})

      assert [copy] = saved(socket)
      assert copy.v == 1
      assert copy.user_id == ctx.user.id
      assert copy.shift_id == socket.assigns.shift.id
      assert copy.key == socket.assigns.cart_key
      assert copy.items == [[ctx.product.id, 1, "1000", [], nil]]

      socket = event(socket, "inc", %{"id" => ctx.product.id})
      assert [%{items: [[_, 2, _, _, _]]}] = saved(socket)

      socket = event(socket, "set_amount_paid", %{"value" => "5000"})
      assert [%{amount_paid: "5000"}] = saved(socket)

      socket = event(socket, "payment", %{"discount" => "100", "tax" => "50"})
      assert [%{discount: "100", tax: "50"}] = saved(socket)

      socket = event(socket, "set_payment_method", %{"method" => "qris"})
      assert [%{payment_method: "qris"}] = saved(socket)

      assert [%{items: []}] = saved(event(socket, "remove", %{"id" => ctx.product.id}))
    end

    test "an event that leaves the cart alone sends nothing", ctx do
      socket = ctx.socket |> hello() |> event("scan", %{"q" => ctx.product.sku})
      assert saved(event(socket, "search", %{"q" => "x"})) == []
      assert saved(event(socket, "review_checkout")) == []
    end

    test "names no product, customer or cost", ctx do
      {:ok, _} =
        Catalog.update_product(store_scope(), ctx.product, %{
          name: "Barang Rahasia",
          purchase_price: "777"
        })

      customer = customer_fixture(%{name: "Pelanggan Contoh", credit_limit: "50000"})

      socket =
        ctx.socket
        |> hello()
        |> event("scan", %{"q" => ctx.product.sku})
        |> event("set_payment_method", %{"method" => "credit"})
        |> event("credit_pick", %{"id" => customer.id})

      assert [%{customer_id: id} = copy] = saved(socket)
      assert id == customer.id
      text = inspect(copy)
      for secret <- ["Rahasia", "777", "Pelanggan"], do: refute(text =~ secret)
    end

    test "a completed sale or a new one empties the copy and changes the key", ctx do
      socket =
        ctx.socket
        |> hello()
        |> event("scan", %{"q" => ctx.product.sku})
        |> event("set_amount_paid", %{"value" => "1000"})

      key = socket.assigns.cart_key
      socket = pay(socket)

      assert socket.assigns.last_sale.client_ref == key
      assert [%{items: [], key: new_key}] = saved(socket)
      assert new_key == socket.assigns.cart_key
      assert new_key != key

      assert [%{items: []}] = saved(event(socket, "new_sale"))
    end

    test "a held cart leaves the tablet, a resumed one is a new cart on it", ctx do
      socket = ctx.socket |> hello() |> event("scan", %{"q" => ctx.product.sku})
      key = socket.assigns.cart_key

      socket = event(socket, "hold", %{"note" => ""})
      assert %{items: []} = List.last(saved(socket))

      [held] = Zahlungs.HeldCarts.list(ctx.user)
      socket = event(socket, "resume_held", %{"id" => held.id})
      assert %{items: [[_, 1, "1000", [], nil]], key: resumed} = List.last(saved(socket))
      assert resumed != key
    end
  end

  describe "a cart already recorded" do
    test "shows the recorded sale instead of making a second one", ctx do
      socket =
        ctx.socket
        |> event("scan", %{"q" => ctx.product.sku})
        |> event("set_amount_paid", %{"value" => "1000"})

      # The first click reached the server, its answer never reached the tablet.
      {:ok, first} =
        Sales.create_sale(ctx.user, [%{product_id: ctx.product.id, quantity: 1}], %{
          amount_paid: "1000",
          client_ref: socket.assigns.cart_key
        })

      socket = pay(socket)

      assert flash(socket, :info) ==
               "Penjualan #{first.code} sudah tercatat sebelumnya. Jangan terima pembayaran lagi."

      assert socket.assigns.last_sale.id == first.id
      assert socket.assigns.cart == []
      assert stock_of(ctx.product) == 9
      assert html(socket) =~ first.code
    end

    # Two screens held one cart, or an item was added while the first click was
    # still on its way: what is on the screen was not sold.
    test "keeps a cart with other contents and says so", ctx do
      socket =
        ctx.socket
        |> event("scan", %{"q" => ctx.product.sku})
        |> event("inc", %{"id" => ctx.product.id})
        |> event("set_amount_paid", %{"value" => "2000"})

      key = socket.assigns.cart_key

      {:ok, first} =
        Sales.create_sale(ctx.user, [%{product_id: ctx.product.id, quantity: 1}], %{
          amount_paid: "1000",
          client_ref: key
        })

      socket = pay(socket)

      assert flash(socket, :error) ==
               "Penjualan #{first.code} sudah tercatat dari keranjang ini dengan isi berbeda. " <>
                 "Periksa struknya sebelum menerima pembayaran."

      assert [%{quantity: 2}] = socket.assigns.cart
      assert socket.assigns.last_sale == nil
      assert socket.assigns.cart_key != key
      assert stock_of(ctx.product) == 9

      # The cashier looked, and this one is another sale.
      assert pay(socket).assigns.last_sale.id != first.id
      assert stock_of(ctx.product) == 7
    end

    test "a cart emptied by hand is another cart", ctx do
      for take_out <- ["remove", "dec"] do
        socket = ctx.socket |> hello() |> event("scan", %{"q" => ctx.product.sku})
        key = socket.assigns.cart_key

        socket = event(socket, take_out, %{"id" => ctx.product.id})
        assert socket.assigns.cart == []
        assert socket.assigns.cart_key != key, take_out
      end
    end
  end
end
