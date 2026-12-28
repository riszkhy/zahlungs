defmodule ZahlungsWeb.ReceiptControllerTest do
  use ZahlungsWeb.ConnCase, async: true

  import Zahlungs.CatalogFixtures
  import Zahlungs.StoresFixtures
  import Zahlungs.ShiftsFixtures

  alias Zahlungs.Sales

  test "renders a print-friendly receipt for authenticated users", %{conn: conn} do
    user = user_on_shift_fixture()
    product = product_fixture(price: Decimal.new("1000"), stock: 10)

    {:ok, sale} =
      Sales.create_sale(user, [%{product_id: product.id, quantity: 2}], %{amount_paid: "2000"})

    conn = conn |> log_in_user(user) |> get("/sales/#{sale.id}/receipt")
    response = html_response(conn, 200)

    assert response =~ sale.code
    # Headed by the store that made the sale.
    assert response =~ "<h1>#{default_store().name}</h1>"
    assert response =~ "window.print()"
    # Standalone page: no app navigation chrome.
    refute response =~ "Manage Products"
  end

  test "redirects guests to the log in page", %{conn: conn} do
    conn = get(conn, "/sales/1/receipt")
    assert redirected_to(conn) == "/users/log_in"
  end

  test "a promoted line shows its promotion on the receipt", %{conn: conn} do
    user = user_on_shift_fixture()
    product = product_fixture(price: Decimal.new("10000"), stock: 10)
    promotion = Zahlungs.PromotionsFixtures.promotion_fixture(%{product_ids: [product.id]})

    {:ok, sale} =
      Sales.create_sale(user, [%{product_id: product.id, quantity: 1}], %{amount_paid: "9000"})

    response = conn |> log_in_user(user) |> get("/sales/#{sale.id}/receipt") |> html_response(200)

    assert response =~ promotion.name
    assert response =~ "Hemat promo"
  end

  test "buy 2 get 1: only the free line names its promotion", %{conn: conn} do
    user = user_on_shift_fixture()
    category = category_fixture()

    [dear, cheap] =
      for price <- ["25000", "5000"],
          do: product_fixture(price: Decimal.new(price), stock: 10, category_id: category.id)

    promotion =
      Zahlungs.PromotionsFixtures.buy_get_fixture(2, 1, %{category_ids: [category.id]})

    {:ok, sale} =
      Sales.create_sale(
        user,
        [%{product_id: dear.id, quantity: 2}, %{product_id: cheap.id, quantity: 1}],
        %{amount_paid: "50000"}
      )

    response = conn |> log_in_user(user) |> get("/sales/#{sale.id}/receipt") |> html_response(200)

    assert length(String.split(response, promotion.name)) == 2
    assert response =~ "Hemat promo"
    refute response =~ "-Rp 0"
  end

  test "a minimum spend has a row of its own, the lines keep their prices", %{conn: conn} do
    user = user_on_shift_fixture()

    [coffee, bread] =
      for price <- ["20000", "14000"], do: product_fixture(price: Decimal.new(price))

    cart = [%{product_id: coffee.id, quantity: 4}, %{product_id: bread.id, quantity: 2}]
    receipt = &(conn |> log_in_user(user) |> get("/sales/#{&1.id}/receipt") |> html_response(200))

    {:ok, before} = Sales.create_sale(user, cart, %{amount_paid: "108000"})
    refute receipt.(before) =~ "Belanja Hemat"

    Zahlungs.PromotionsFixtures.spend_fixture("100000", "10000", %{name: "Belanja Hemat"})
    {:ok, sale} = Sales.create_sale(user, cart, %{amount_paid: "98000"})
    response = receipt.(sale)

    for amount <- ["80.000,00", "28.000,00"],
        do: assert(response =~ ~s(<td class="r">Rp #{amount}</td>))

    assert response =~ ~s(<span>Subtotal</span><span>Rp 108.000,00</span>)
    assert response =~ ~s(<span>Belanja Hemat</span><span class="whole">-Rp 10.000,00</span>)
    assert response =~ ~s(<span>Total</span><span>Rp 98.000,00</span>)
    assert length(String.split(response, "Belanja Hemat")) == 2
    refute response =~ "Hemat promo"
  end

  test "the receipt says how the sale was paid", %{conn: conn} do
    user = user_on_shift_fixture()
    product = product_fixture(price: Decimal.new("5000"), stock: 10)

    {:ok, qris} =
      Sales.create_sale(user, [%{product_id: product.id, quantity: 1}], %{
        amount_paid: "5000",
        payment_method: "qris"
      })

    {:ok, cash} =
      Sales.create_sale(user, [%{product_id: product.id, quantity: 1}], %{amount_paid: "5000"})

    conn = log_in_user(conn, user)
    qris_html = conn |> get("/sales/#{qris.id}/receipt") |> html_response(200)
    cash_html = conn |> get("/sales/#{cash.id}/receipt") |> html_response(200)

    assert qris_html =~ ~r/<span>Cara bayar<\/span><span>QRIS<\/span>/
    assert cash_html =~ ~r/<span>Cara bayar<\/span><span>Tunai<\/span>/
  end

  test "a transfer receipt names the account, a cash one doesn't", %{conn: conn} do
    user = user_on_shift_fixture()
    product = product_fixture(price: Decimal.new("5000"), stock: 10)
    account = transfer_account_fixture(%{account_number: "1234567890"})

    {:ok, transfer} =
      Sales.create_sale(user, [%{product_id: product.id, quantity: 1}], %{
        payment_method: "transfer",
        transfer_account_id: account.id
      })

    {:ok, cash} =
      Sales.create_sale(user, [%{product_id: product.id, quantity: 1}], %{amount_paid: "5000"})

    conn = log_in_user(conn, user)
    transfer_html = conn |> get("/sales/#{transfer.id}/receipt") |> html_response(200)
    cash_html = conn |> get("/sales/#{cash.id}/receipt") |> html_response(200)

    assert transfer_html =~
             ~r/<span>Ke<\/span><span>Bank Contoh 1234567890 a\.n\. Toko Contoh<\/span>/

    refute cash_html =~ "<span>Ke</span>"
  end
end
