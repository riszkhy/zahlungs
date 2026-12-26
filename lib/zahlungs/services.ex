defmodule Zahlungs.Services do
  @moduledoc """
  PPOB services (Fase 0, no provider API): the products a store sells besides
  goods, their price, and the services sold. The cashier does the top-up in
  the provider's own app; Zahlungs records the money and the result.

  ## Price

  `margin(x)` is the product's rupiah margin, or `x × percent / 100` rounded up
  to the whole rupiah. A product with `price_rounding` (100, 500 or 1000)
  rounds the price below up to that multiple; the cost is never rounded, so
  the difference is the shop's.

    * pulsa, paket data, token PLN: cost = the product's cost,
      price = cost + margin(cost).
    * a bill (tagihan): cost = bill + provider fee × months (the product's cost),
      price = bill + admin fee × months (a rupiah margin), or bill + percent of
      the bill. A bill entered by hand (Fase 0) is one month.

  ## Transactions

  A service is recorded when the money is taken (`record/3`, status
  `processing`). The store is the cashier's shift's store and the deposit
  account is that store's; neither comes from the caller.
  """

  import Ecto.Query, warn: false
  require Logger
  alias Zahlungs.Repo

  alias Zahlungs.Accounts.User

  alias Zahlungs.{
    Accounts,
    CentralServices,
    Deposits,
    LocalTime,
    Organizations,
    Scope,
    ServiceWallets,
    Shifts,
    Stores
  }

  alias Zahlungs.TransferAccounts
  alias Zahlungs.Shifts.Shift
  alias Zahlungs.Services.{Brand, BrandPrefix, CatalogCache, CentralCatalog, Commissions}
  alias Zahlungs.Services.{Dispatcher, Inquiry}
  alias Zahlungs.Services.{Pricing, Product}
  alias Zahlungs.Services.{Provider, Reconciliation, Ref, Settling, Transaction}

  @category_labels [
    {"pulsa", "Pulsa"},
    {"paket_data", "Paket data"},
    {"token_pln", "Token PLN"},
    {"tagihan", "Tagihan"}
  ]

  @doc "The categories as `{value, label}` pairs, in display order."
  def categories, do: @category_labels

  ## Cashier commission (see `Zahlungs.Services.Commissions`)

  defdelegate commission_rates, to: Commissions, as: :rates
  defdelegate commission_percent(category), to: Commissions, as: :percent
  defdelegate save_commission_rates(user, values), to: Commissions, as: :save_rates
  defdelegate commission(transaction), to: Commissions
  defdelegate shift_commission(shift), to: Commissions, as: :shift_total
  defdelegate commission_report(scope, date_from, date_to), to: Commissions, as: :report

  defdelegate commission_details(scope, user_id, date_from, date_to),
    to: Commissions,
    as: :details

  ## Reconciliation with the provider (see `Zahlungs.Services.Reconciliation`)

  @doc """
  Matches `account`'s api services with the provider's history of `date` (a
  day in the default zone): `{:ok, %{rows: rows, summary: summary, date:
  date}}`, or `{:error, :not_admin | :future_date | :unsupported |
  :credentials | :unavailable}`, refused before the provider is asked where
  it can be. Nothing is stored and no service changes.
  """
  def reconcile(admin, account, date, today \\ LocalTime.today()),
    do: Reconciliation.run(admin, account, date, today)

  defdelegate reconciliation_summary(rows), to: Reconciliation, as: :summarize

  ## Products

  @doc """
  Lists products that aren't deleted, by name.

  Options: `:category`, `:operator`, `:active` (`true`/`false`), and
  `:limit` / `:offset` for a page.

  They are the platform operator's products the organization priced
  (`Zahlungs.Services.CentralCatalog`), and on its own deposit accounts also
  those it once typed itself that the operator doesn't have.
  """
  def list_products(opts \\ []) do
    source = CentralServices.source(Repo.get_org_id())
    linked = CentralCatalog.list_products(source, opts)
    products = if source == "central", do: linked, else: with_typed(linked, opts)
    if limit = opts[:limit], do: Enum.slice(products, opts[:offset] || 0, limit), else: products
  end

  defp with_typed(linked, opts) do
    typed = opts |> products_query() |> Repo.all()
    Enum.sort_by(linked ++ typed, &{String.downcase(&1.name), &1.id})
  end

  @doc "Counts the products `list_products/1` lists with the same filters."
  def count_products(opts \\ []), do: opts |> list_products() |> length()

  defp products_query(opts) do
    Product
    |> where([p], is_nil(p.deleted_at) and is_nil(p.central_product_id))
    |> filter(:category, opts[:category])
    |> filter(:operator, opts[:operator])
    |> filter(:active, opts[:active])
  end

  defp page(query, nil, _offset), do: query
  defp page(query, limit, offset), do: query |> limit(^limit) |> offset(^(offset || 0))

  defp filter(query, _field, nil), do: query
  defp filter(query, _field, ""), do: query
  defp filter(query, :category, category), do: where(query, [p], p.category == ^category)

  # "other": pulsa and paket data without a brand (token PLN and bills have none).
  defp filter(query, :operator, "other"),
    do: where(query, [p], is_nil(p.operator) and p.category in ["pulsa", "paket_data"])

  defp filter(query, :operator, operator), do: where(query, [p], p.operator == ^operator)
  defp filter(query, :active, active), do: where(query, [p], p.active == ^active)

  @doc "Gets one of the organization's own products that isn't deleted (raises otherwise)."
  def get_product!(id) do
    Repo.one!(
      from p in Product,
        where: p.id == ^id and is_nil(p.deleted_at) and is_nil(p.central_product_id)
    )
  end

  def create_product(attrs \\ %{}) do
    %Product{}
    |> Product.changeset(attrs)
    |> Repo.insert()
  end

  def update_product(%Product{} = product, attrs) do
    product
    |> Product.changeset(attrs)
    |> Repo.update()
  end

  @doc "Soft delete: hidden from lists, kept for the transactions that name it."
  def delete_product(%Product{} = product) do
    product
    |> Ecto.Changeset.change(deleted_at: NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second))
    |> Repo.update()
  end

  def change_product(%Product{} = product, attrs \\ %{}) do
    Product.changeset(product, attrs)
  end

  ## Price

  @doc """
  The price to the customer and the cost to the shop, for a product and (for a
  bill, tagihan) the bill and its months (`sheets`). A bill without a positive
  amount has no price.
  """
  def price_for(%Product{} = product, bill_amount, sheets \\ 1) do
    if Product.bill?(product) do
      bill = to_decimal(bill_amount)

      if Decimal.gt?(bill, 0) do
        {:ok,
         %{
           price: rounded(product, Decimal.add(bill, bill_margin(product, bill, sheets))),
           cost: Decimal.add(bill, Decimal.mult(product.cost, sheets))
         }}
      else
        {:error, :bill_required}
      end
    else
      price = Decimal.add(product.cost, margin(product, product.cost))
      {:ok, %{price: rounded(product, price), cost: product.cost}}
    end
  end

  ## Inquiry (Fase 1)

  @inquiry_timeout 15_000
  @inquiry_lifetime 15 * 60

  @doc """
  Asks the provider about a bill (tagihan), or a token PLN meter's owner, for a cashier on an open shift in a store
  with an api deposit account, and keeps the answer for 15 minutes
  (`Zahlungs.Services.Inquiry`). The provider gets 15 seconds.

  Returns `{:ok, inquiry}` (with its product) or `{:error, reason}`:
  `:no_open_shift`, `:no_deposit_account`, `:not_api`, `:product_unavailable`
  (not an active bill product), `:no_provider_code`, the provider's
  `:not_found` / `:already_paid` / `:unavailable` / `{:rejected, message}`, or a
  changeset (the customer number).

  `opts[:months]` (a number or text) is how many months the customer pays, for
  a bill product that asks (`ask_months`): blank means 1, 1 to 12 is that many,
  anything else is `{:error, :invalid_months}` before the provider is asked.
  A product that doesn't ask ignores it. The months go to the provider with the
  payment too, so when its answer states another month count the bill is
  refused (`{:error, {:rejected, "Penyedia menagih N bulan. ..."}}`, nothing
  stored) and the cashier asks again for that many; an answer that states no
  count is taken as the months asked.
  """
  def inquire(%User{} = user, product_id, customer_ref, opts \\ []) do
    Repo.put_org_id(user.organization_id)

    with {:ok, shift} <- open_shift(user),
         store = Stores.get_store!(shift.store_id),
         {:ok, seller} <- seller(store, CentralServices.source(store.organization_id)),
         :ok <- if(seller.channel == "api", do: :ok, else: {:error, :not_api}),
         {:ok, product} <- sellable_product(product_id, seller.source),
         {:ok, kind} <- checkable(product),
         {:ok, months} <- months_asked(product, kind, opts[:months]),
         changeset =
           Inquiry.number_changeset(
             %Inquiry{
               store_id: store.id,
               user_id: user.id,
               service_product_id: product.id,
               source: seller.source,
               deposit_account_id: seller.account && seller.account.id,
               ref_id: Ref.generate("Q", store.id),
               kind: kind,
               months: months
             },
             %{customer_ref: customer_ref || ""}
           ),
         {:ok, inquiry} <- Ecto.Changeset.apply_action(changeset, :insert),
         {:ok, answer} <- seller |> ask_provider(product, inquiry) |> own_words(seller),
         :ok <- same_months(months, answer) do
      changeset
      |> Inquiry.answer_changeset(answer)
      |> Ecto.Changeset.put_change(:expires_at, NaiveDateTime.add(now(), @inquiry_lifetime))
      |> Repo.insert()
      |> case do
        {:ok, inquiry} -> {:ok, quoted(%{inquiry | service_product: product})}
        error -> error
      end
    end
  end

  # A central bill leaves with its price instead of the provider's total: the
  # difference with its cost is the operator's fee.
  defp quoted(%Inquiry{source: "central", kind: "bill"} = inquiry) do
    price = inquiry_price(inquiry)
    %{inquiry | quoted: price, provider_total: nil, provider_admin: nil}
  end

  defp quoted(inquiry), do: inquiry

  # The provider's refusals may tell of the operator's account or prices. These
  # are `Provider.Sbi.Reply`'s own words about the customer's number.
  @harmless_refusals ["Tagihan belum tersedia.", "Nomor meter diblokir."]

  defp own_words({:error, {:rejected, message}}, %{source: "central"})
       when message not in @harmless_refusals do
    Logger.warning("Central service check refused: #{message}")

    {:error, {:rejected, "Penyedia menolak pengecekan ini. Hubungi pengelola Zahlungs."}}
  end

  defp own_words(answer, _seller), do: answer

  @doc """
  What an inquired bill costs the customer and the shop: `%{price, cost}`. The
  customer pays the provider's total (bill and the provider's admin) plus the
  shop's `api_extra_fee` per sheet; the shop's cost is the provider's total
  until the provider says what it actually charged.
  """
  def inquiry_price(%Inquiry{kind: "customer", service_product: %Product{} = product}) do
    {:ok, price} = price_for(product, nil)
    price
  end

  def inquiry_price(%Inquiry{quoted: %{} = quoted}), do: quoted

  def inquiry_price(%Inquiry{source: "central", service_product: %Product{} = product} = bill),
    do: CentralCatalog.bill_price(product, bill.provider_total || bill.bill_amount, bill.sheets)

  def inquiry_price(%Inquiry{service_product: %Product{} = product} = inquiry) do
    total = inquiry.provider_total || inquiry.bill_amount

    %{
      price:
        rounded(product, Decimal.add(total, Decimal.mult(product.api_extra_fee, inquiry.sheets))),
      cost: total
    }
  end

  defp open_shift(user) do
    case Shifts.current_shift(user) do
      nil -> {:error, :no_open_shift}
      shift -> {:ok, shift}
    end
  end

  # Who sells in the store now: the platform operator, through the provider, or
  # the store's own deposit account in its mode.
  defp seller(_store, "central"),
    do: {:ok, %{source: "central", account: nil, channel: "api"}}

  defp seller(store, _own) do
    case Deposits.get_active_account(store.deposit_account_id) do
      nil ->
        {:error, :no_deposit_account}

      account ->
        channel = if Deposits.api?(account), do: "api", else: "manual"
        {:ok, %{source: "own", account: account, channel: channel}}
    end
  end

  @doc """
  How the store sells services now: `"api"` (through the provider, also on
  central services), `"manual"`, or nil when it can't.
  """
  def sales_channel(%Stores.Store{} = store) do
    with %{channel: channel} <- selling(store), do: channel
  end

  @doc """
  What the store sells services through now, `%{source, account_id, channel}`,
  or nil when it can't. When it changes, what a screen has chosen is over; see
  `subscribe_selling/1`.
  """
  def selling(%Stores.Store{} = store) do
    case seller(store, CentralServices.source(store.organization_id)) do
      {:ok, %{account: account} = seller} ->
        %{source: seller.source, account_id: account && account.id, channel: seller.channel}

      {:error, _reason} ->
        nil
    end
  end

  # What the provider is asked about: a bill, or the owner of a token PLN meter.
  defp checkable(%Product{category: category} = product)
       when category in ["tagihan", "token_pln"] do
    cond do
      blank_code?(product) -> {:error, :no_provider_code}
      category == "tagihan" -> {:ok, "bill"}
      true -> {:ok, "customer"}
    end
  end

  defp checkable(_product), do: {:error, :product_unavailable}

  defp blank_code?(%Product{provider_code: code}), do: code in [nil, ""]

  # The payment goes out with the months asked, so a bill the provider states for
  # other months must not be priced: the cashier asks again for its months.
  defp same_months(months, %{sheets: sheets})
       when is_integer(months) and is_integer(sheets) and sheets != months do
    {:error,
     {:rejected, "Penyedia menagih #{sheets} bulan. Pilih #{sheets} bulan lalu cek tagihan lagi."}}
  end

  defp same_months(_months, _answer), do: :ok

  # Only a bill product that asks has months; for anything else they're ignored.
  defp months_asked(%Product{ask_months: true}, "bill", asked), do: parse_months(asked)
  defp months_asked(_product, _kind, _asked), do: {:ok, nil}

  defp parse_months(nil), do: {:ok, 1}
  defp parse_months(months) when is_integer(months) and months in 1..12, do: {:ok, months}

  defp parse_months(months) when is_binary(months) do
    case String.trim(months) do
      "" ->
        {:ok, 1}

      text ->
        case Integer.parse(text) do
          {n, ""} when n in 1..12 -> {:ok, n}
          _ -> {:error, :invalid_months}
        end
    end
  end

  defp parse_months(_months), do: {:error, :invalid_months}

  # The provider gets @inquiry_timeout; past that it counts as unavailable.
  defp ask_provider(seller, product, inquiry) do
    connection =
      if seller.source == "central",
        do: CentralServices.provider_connection(),
        else: Deposits.provider(seller.account)

    case connection do
      {:ok, adapter, credentials} ->
        task =
          Task.async(fn ->
            adapter.inquiry(credentials, %{
              ref_id: inquiry.ref_id,
              product_code: product.provider_code,
              check_code: product.provider_check_code,
              customer_ref: inquiry.customer_ref,
              kind: if(inquiry.kind == "customer", do: :customer, else: :bill),
              months: inquiry.months
            })
          end)

        case Task.yield(task, @inquiry_timeout) || Task.shutdown(task, :brutal_kill) do
          {:ok, answer} -> answer
          _ -> {:error, :unavailable}
        end

      _ ->
        {:error,
         {:rejected,
          "Kredensial penyedia tidak bisa dibaca. Minta admin menghubungi pengelola Zahlungs."}}
    end
  end

  ## Recording

  @doc """
  Records a service when the cashier takes the money: status `processing`, on
  the cashier's open shift, in that shift's store, against the store's deposit
  account, or, for an organization on central services, through the platform
  operator's account and against the organization's prepaid balance: its cost
  (harga usaha) is cut here, in the same transaction. The price and cost are
  worked out here and copied onto the transaction.

  `attrs` (string keys): `"customer_ref"`, `"bill_amount"` (tagihan PLN only),
  `"payment_method"` (default `"cash"`), `"transfer_account_id"` (transfer only),
  `"amount_paid"` (cash only) and
  `"expected_price"`: the price the cashier quoted, when the screen knows it.

  Returns `{:ok, transaction}` or `{:error, reason}`: `:payment_method_off`, `:no_open_shift`,
  `:no_deposit_account`, `:insufficient_balance` (central), `:product_unavailable`,
  `:bill_required`, `:insufficient_payment`, `:price_changed` (the product's price is no longer the
  quoted one), `:transfer_account_required`, `:transfer_account_off`,
  `:transfer_account_changed` (`"transfer_expected"`, the label shown, differs), or a
  changeset (the customer number).
  """
  def record(%User{} = user, product_id, attrs) do
    # The cashier decides whose products and stores these are.
    Repo.put_org_id(user.organization_id)
    methods = Organizations.paid_methods(user.organization_id)

    with :ok <- Organizations.check_payment_method(attrs["payment_method"], methods),
         do: do_record(user, product_id, attrs)
  end

  defp do_record(user, product_id, attrs) do
    fn ->
      case insert_transaction(user, product_id, attrs) do
        {:ok, transaction} -> transaction
        {:error, reason} -> Repo.rollback(reason)
      end
    end
    |> Repo.retry_transaction()
    |> dispatch_api()
  end

  # An api service goes to the provider only once it is committed.
  defp dispatch_api({:ok, %Transaction{channel: "api"} = transaction} = result) do
    announce_wallet(transaction)
    Dispatcher.dispatch(transaction)
    result
  end

  defp dispatch_api(result), do: result

  # Runs inside record/3's transaction: the shift stays locked until it ends.
  defp insert_transaction(user, product_id, attrs) do
    with {:ok, shift} <- Shifts.lock_current_shift(user),
         store = Stores.get_store!(shift.store_id),
         {:ok, seller} <- seller(store, CentralServices.lock_source(store.organization_id)),
         {:ok, product} <- sellable_product(product_id, seller.source),
         channel = seller.channel,
         :ok <- sellable_through(channel, product),
         {:ok, bill} <- bill_details(seller, product, store, attrs),
         {:ok, %{price: price, cost: cost}} <- priced(product, bill),
         :ok <- check_quoted_price(attrs["expected_price"], price),
         {:ok, payment} <- settle(attrs, price),
         {:ok, transfer} <-
           TransferAccounts.lock_for(
             payment.method,
             attrs["transfer_account_id"],
             attrs["transfer_expected"]
           ),
         :ok <- use_inquiry(bill.inquiry) do
      code = generate_code(store)
      commission = Commissions.rate_for(user, product.category)

      %Transaction{
        store_id: store.id,
        shift_id: shift.id,
        user_id: user.id,
        service_product_id: product.id,
        source: seller.source,
        deposit_account_id: seller.account && seller.account.id,
        code: code,
        ref_id: transaction_ref(channel, store, code, bill.inquiry),
        provider_code: if(channel == "api", do: product.provider_code),
        quoted_cost: cost,
        provider_cost: provider_cost(seller, product, bill.inquiry),
        channel: channel,
        category: product.category,
        product_name: product.name,
        bill_amount: bill.amount,
        sheets: bill.sheets,
        customer_name: bill.customer_name,
        customer_details: bill.customer_details,
        period: bill.period,
        service_inquiry_id: bill.inquiry && bill.inquiry.id,
        price: price,
        cost: cost,
        commission_percent: commission.percent,
        commission_amount: commission.amount,
        amount_paid: payment.amount_paid,
        change_due: payment.change_due
      }
      |> Transaction.record_changeset(%{
        customer_ref: bill.customer_ref || attrs["customer_ref"] || "",
        payment_method: payment.method
      })
      |> Ecto.Changeset.change(transfer)
      |> Repo.insert()
      |> follow_wallet()
    end
  end

  # What the operator is about to pay for a central service: a bill's total
  # from its inquiry, else the product's cost.
  defp provider_cost(%{source: "own"}, _product, _inquiry), do: nil

  defp provider_cost(_central, _product, %Inquiry{kind: "bill"} = inquiry),
    do: inquiry.provider_total || inquiry.bill_amount

  defp provider_cost(_central, product, _inquiry), do: CentralCatalog.provider_cost(product)

  # After every change of a service's status, last in its transaction: the
  # wallet is the last row locked. Only a new service can be refused.
  defp follow_wallet({:ok, %Transaction{source: "central"} = transaction}),
    do: ServiceWallets.follow(transaction, organization_id(transaction))

  defp follow_wallet(result), do: result

  # After the commit.
  defp announce_wallet(%Transaction{source: "central"} = transaction),
    do: transaction |> organization_id() |> ServiceWallets.announce_change()

  defp announce_wallet(_own), do: :ok

  defp organization_id(%Transaction{store_id: store_id}),
    do: Repo.get!(Stores.Store, store_id, skip_org_id: true).organization_id

  # A bill from an inquiry is priced from the provider's answer; anything else
  # from the product.
  defp priced(%Product{} = product, %{inquiry: %Inquiry{kind: "bill"} = inquiry}),
    do: {:ok, inquiry_price(%{inquiry | service_product: product})}

  defp priced(product, bill), do: price_for(product, bill.amount, bill.sheets)

  # What the provider knows the service by: a bill keeps its inquiry's ref (the
  # provider pays the bill it was asked about); other api services get their
  # own, unique across organizations; a manual one is its code.
  defp transaction_ref("api", _store, _code, %Inquiry{kind: "bill", ref_id: ref_id})
       when is_binary(ref_id),
       do: ref_id

  defp transaction_ref("api", store, _code, _inquiry), do: Ref.generate("Z", store.id)
  defp transaction_ref(_manual, _store, code, _inquiry), do: code

  # Through the provider, a product needs the vendor's code, and one the vendor
  # last said it can't sell (out of order, out of stock, unknown) is refused.
  defp sellable_through("api", product) do
    cond do
      blank_code?(product) -> {:error, :no_provider_code}
      product.provider_status not in [nil, "normal"] -> {:error, :product_unavailable}
      true -> :ok
    end
  end

  defp sellable_through(_manual, _product), do: :ok

  # An api bill, and a token PLN with the owner check, come from their
  # inquiry, locked and checked here: the shift's store, the same product,
  # unused, not expired. Anything else (a token without the check, like
  # pulsa) is entered.
  defp bill_details(
         %{channel: "api", source: source},
         %Product{category: category} = product,
         store,
         attrs
       )
       when category == "tagihan" or (category == "token_pln" and product.owner_check) do
    case lock_inquiry(attrs["inquiry_id"], store, product, source) do
      nil ->
        {:error, :inquiry_expired}

      inquiry ->
        {:ok,
         %{
           amount: inquiry.bill_amount,
           sheets: inquiry.sheets,
           customer_ref: inquiry.customer_ref,
           customer_name: inquiry.customer_name,
           customer_details: inquiry.details,
           period: inquiry.period,
           inquiry: inquiry
         }}
    end
  end

  defp bill_details(_seller, product, _store, attrs) do
    {:ok,
     %{
       amount: bill_amount(product, attrs),
       sheets: 1,
       customer_ref: nil,
       customer_name: nil,
       customer_details: nil,
       period: nil,
       inquiry: nil
     }}
  end

  # One made for the other source was priced, and is known, elsewhere.
  defp lock_inquiry(id, store, product, source) do
    case Integer.parse(to_string(id)) do
      {id, ""} ->
        now = now()

        Repo.one(
          from i in Inquiry,
            where:
              i.id == ^id and i.store_id == ^store.id and i.service_product_id == ^product.id and
                i.source == ^source and is_nil(i.used_at) and i.expires_at > ^now,
            lock: "FOR UPDATE"
        )

      _ ->
        nil
    end
  end

  defp use_inquiry(nil), do: :ok

  defp use_inquiry(%Inquiry{id: id}) do
    Repo.update_all(from(i in Inquiry, where: i.id == ^id), set: [used_at: now()])
    :ok
  end

  ## Sending (Fase 1)

  @doc """
  Sends an api service to its provider, once: only a `processing` api service
  with no `sent_at` is sent, and `sent_at` is committed before the call, so a
  crash afterwards leaves a service the status checker asks about instead of
  paying again. The answer goes through `apply_result/2`; a timeout or network
  error leaves it pending.
  """
  def send_payment(transaction_id) do
    case claim_for_sending(transaction_id) do
      {:ok, transaction, adapter, credentials, request} ->
        result =
          case adapter.pay(credentials, request) do
            {:ok, result} ->
              result

            {:error, _} ->
              %{status: :pending, provider_ref: nil, message: "Belum ada jawaban penyedia"}
          end

        apply_result(transaction.id, result)
        :ok

      {:no_provider, transaction} ->
        apply_result(transaction.id, %{
          status: :pending,
          provider_ref: nil,
          message:
            "Kredensial penyedia tidak bisa dibaca. Minta admin menghubungi pengelola Zahlungs."
        })

        :ok

      :skip ->
        :ok
    end
  end

  defp claim_for_sending(transaction_id) do
    fn -> transaction_id |> lock_transaction() |> claim() end
    |> Repo.transaction()
    |> case do
      {:ok, claimed} -> claimed
      _ -> :skip
    end
  end

  # Inside claim_for_sending/1's transaction, on the locked row.
  defp claim(%Transaction{status: "processing", channel: "api", sent_at: nil} = transaction) do
    enter_store_organization(transaction)

    case connection_for(transaction) do
      {:ok, adapter, credentials} ->
        {:ok, sent} = transaction |> Ecto.Changeset.change(sent_at: now()) |> Repo.update()
        {:ok, sent, adapter, credentials, provider_request(sent)}

      _ ->
        {:no_provider, transaction}
    end
  end

  defp claim(_transaction), do: :skip

  # The account that sent a service, or will: the one of its own source, whatever
  # the organization sells through now. In the organization of its store.
  defp connection_for(%Transaction{source: "central"}),
    do: CentralServices.provider_connection()

  defp connection_for(%Transaction{deposit_account_id: id}),
    do: id |> Deposits.get_account!() |> Deposits.connection()

  @doc false
  # What the provider is sent about a service (pay and status alike).
  def provider_request(%Transaction{} = transaction) do
    # Only a bill is paid against its inquiry; a token PLN's owner check is not.
    {inquiry_ref, months} =
      (transaction.service_inquiry_id &&
         Repo.one(
           from i in Inquiry,
             where: i.id == ^transaction.service_inquiry_id and i.kind == "bill",
             select: {i.inquiry_ref, i.months}
         )) || {nil, nil}

    %{
      ref_id: transaction.ref_id,
      product_code: transaction.provider_code || product_code(transaction),
      customer_ref: transaction.customer_ref,
      inquiry_ref: inquiry_ref,
      months: months
    }
  end

  # Services recorded before vendor codes were copied read the product's.
  defp product_code(%Transaction{service_product_id: id}),
    do: Repo.one(from p in Product, where: p.id == ^id, select: p.provider_code)

  # Background work has no user: the store says whose data this is.
  defp enter_store_organization(%Transaction{store_id: store_id}) do
    store = Repo.get!(Zahlungs.Stores.Store, store_id, skip_org_id: true)
    Repo.put_org_id(store.organization_id)
  end

  defp lock_transaction(id) do
    Repo.one(from t in Transaction, where: t.id == ^id, lock: "FOR UPDATE")
  end

  @doc """
  The one way an api service gets the provider's answer — from `pay`, a
  callback or a status check. Locks the row; only a `processing` service
  changes, so a late or repeated answer is `{:ok, :already_final}`.

  A failure on a shift already closed is flagged `failed_after_shift_close`:
  the closed shift's figures stay as they were (see `shift_totals/1`).

  An answer may also carry `actual_cost` (what the provider charged: it
  becomes `cost`, and marks the product's `provider_price` when above the
  product's cost) and `payload` (the raw answer, kept up to 4000 characters).
  `:refunded` on a processing service is a failure.

  An answer that contradicts a final status — a refund after success, or a
  success after failure — changes nothing but `review_reason`, for an admin to
  decide (`resolve_review/3`). Every change is broadcast to the store
  (`subscribe/1`).
  """
  def apply_result(transaction_id, result) do
    fn ->
      case lock_transaction(transaction_id) do
        %Transaction{status: "processing"} = transaction -> settle_result(transaction, result)
        %Transaction{} = transaction -> hold_contradiction(transaction, result)
        nil -> :already_final
      end
    end
    |> Repo.retry_transaction()
    |> tap(fn
      {:ok, %Transaction{} = updated} -> broadcast(updated)
      _ -> :ok
    end)
  end

  defp settle_result(transaction, result) do
    changes = result_changes(transaction, result)

    {:ok, updated} =
      transaction
      |> Ecto.Changeset.change(for_organization(transaction, changes, result))
      |> Ecto.Changeset.change(answer_copies(transaction, result))
      |> Repo.update()
      |> follow_wallet()

    note_vendor_price(updated, result)
    updated
  end

  # The provider's words may tell of the operator's account or prices: for a
  # central service they go to `provider_note`, and the organization reads what
  # they come down to.
  defp for_organization(%Transaction{source: "central"}, changes, result) do
    message =
      case changes[:status] do
        "success" -> nil
        "failed" -> "Gagal di penyedia"
        nil -> "Belum ada jawaban penyedia"
      end

    changes |> Map.put(:provider_message, message) |> Map.merge(provider_note(result))
  end

  defp for_organization(_own, changes, _result), do: changes

  defp provider_note(result) do
    case Map.get(result, :message) do
      nil -> %{}
      message -> %{provider_note: clip(message, 255)}
    end
  end

  # What the provider charged is a central service's `provider_cost`: the
  # difference is the operator's, and harga usaha stays as it was cut.
  defp answer_copies(transaction, result) do
    cost = if transaction.source == "central", do: :provider_cost, else: :cost

    %{
      cost => Map.get(result, :actual_cost),
      :provider_payload => clip(Map.get(result, :payload), 4000),
      :bill_reference => clip(Map.get(result, :bill_reference), 64),
      :meter_reading => clip(Map.get(result, :meter_reading), 40)
    }
    |> Map.reject(fn {_field, value} -> is_nil(value) end)
  end

  defp note_vendor_price(%Transaction{source: "central"}, _result), do: :ok

  # The provider charges more than the product's cost, a linked one's being the
  # operator's: the admin should see it.
  defp note_vendor_price(%Transaction{service_product_id: id}, %{actual_cost: %Decimal{} = cost}) do
    {category, expected} =
      Repo.one!(
        from(p in Product,
          left_join: c in assoc(p, :central_product),
          where: p.id == ^id,
          select: {coalesce(c.category, p.category), coalesce(c.cost, p.cost)}
        ),
        skip_org_id: true
      )

    # A bill's actual cost is the whole bill, not comparable with its fee.
    if category != "tagihan" and Decimal.lt?(expected, cost) do
      Repo.update_all(
        from(p in Product, where: p.id == ^id),
        [set: [provider_price: cost, provider_checked_at: now()]],
        skip_org_id: true
      )
    end
  end

  defp note_vendor_price(_transaction, _result), do: :ok

  defp hold_contradiction(
         %Transaction{status: "success"} = transaction,
         %{status: :refunded} = r
       ),
       do: hold(transaction, "Penyedia melaporkan refund", r)

  defp hold_contradiction(%Transaction{status: "success"} = transaction, %{status: :failed} = r),
    do: hold(transaction, "Penyedia melaporkan gagal setelah berhasil", r)

  # The token/SN comes along, for the admin who decides it was a success.
  defp hold_contradiction(%Transaction{status: "failed"} = transaction, %{status: :success} = r) do
    save_review(
      transaction,
      Map.merge(late_cost(transaction, r), %{
        review_reason: "Penyedia melaporkan berhasil setelah transaksi gagal",
        token_sn: r |> Map.get(:token_sn) |> clip(64),
        provider_ref: clip(Map.get(r, :provider_ref), 255) || transaction.provider_ref
      })
    )
  end

  # No contradiction, but a central service marked by hand still has the cost
  # expected when it was recorded: what SBI says it charged takes its place.
  # The organization's balance isn't touched: it paid harga usaha. A token/SN
  # or reference still missing is filled in, never replaced: the customer paid
  # for that token.
  defp hold_contradiction(
         %Transaction{status: "success", source: "central", id: id} = transaction,
         %{status: :success} = result
       ) do
    with %Decimal{} = cost <- Map.get(result, :actual_cost) do
      Repo.update_all(from(t in Transaction, where: t.id == ^id), set: [provider_cost: cost])
    end

    changeset =
      Ecto.Changeset.change(transaction, %{
        token_sn: transaction.token_sn || clip(Map.get(result, :token_sn), 64),
        provider_ref: transaction.provider_ref || clip(Map.get(result, :provider_ref), 255)
      })

    if changeset.changes == %{}, do: :already_final, else: Repo.update!(changeset)
  end

  defp hold_contradiction(_transaction, _result), do: :already_final

  # What the operator was charged for a central service that failed here,
  # whatever is decided about it.
  defp late_cost(%Transaction{source: "central"}, %{actual_cost: %Decimal{} = cost}),
    do: %{provider_cost: cost}

  defp late_cost(_transaction, _result), do: %{}

  defp hold(%Transaction{source: "central"} = transaction, reason, result),
    do: save_review(transaction, Map.put(provider_note(result), :review_reason, reason))

  defp hold(transaction, reason, result) do
    reason = "#{reason}: #{Map.get(result, :message) || "-"}"
    save_review(transaction, %{review_reason: clip(reason, 255)})
  end

  defp save_review(transaction, changes) do
    {:ok, held} = transaction |> Ecto.Changeset.change(changes) |> Repo.update()
    held
  end

  defp result_changes(transaction, %{status: :refunded} = result),
    do: result_changes(transaction, %{result | status: :failed})

  defp result_changes(_transaction, %{status: :success} = result) do
    %{
      status: "success",
      token_sn: result |> Map.get(:token_sn) |> clip(64),
      provider_ref: result |> Map.get(:provider_ref) |> clip(255),
      provider_message: nil,
      resolved_at: now(),
      last_checked_at: now()
    }
  end

  defp result_changes(transaction, %{status: :failed} = result) do
    %{
      status: "failed",
      provider_message: result |> Map.get(:message, "Gagal di penyedia") |> clip(255),
      resolved_at: now(),
      last_checked_at: now(),
      failed_after_shift_close: Settling.shift_closed?(transaction)
    }
  end

  defp result_changes(transaction, %{status: :pending} = result) do
    %{
      provider_ref: clip(Map.get(result, :provider_ref), 255) || transaction.provider_ref,
      provider_message: clip(Map.get(result, :message), 255) || transaction.provider_message,
      last_checked_at: now()
    }
  end

  defp clip(nil, _max), do: nil
  defp clip(value, max), do: value |> to_string() |> String.slice(0, max)

  ## Status checks (Fase 1)

  @recheck_after 30

  @doc """
  Asks the provider how an api service is doing, now (the cashier's "Cek
  status", and the status checker). A service never sent is sent instead,
  once. A provider that doesn't know the `ref_id` leaves it pending, with a
  message to look it up in the provider's own app — it is never paid again.
  """
  def check_status(transaction_id) do
    case Repo.get(Transaction, transaction_id) do
      %Transaction{status: "processing", channel: "api", sent_at: nil} = transaction ->
        send_payment(transaction.id)
        {:ok, Repo.get!(Transaction, transaction.id)}

      %Transaction{status: "processing", channel: "api"} = transaction ->
        ask_status(transaction)

      _ ->
        {:ok, :already_final}
    end
  end

  defp ask_status(transaction) do
    apply_result(transaction.id, provider_status(transaction))
  end

  # What the provider says about a sent service now; no answer is pending.
  defp provider_status(transaction) do
    enter_store_organization(transaction)

    with {:ok, adapter, credentials} <- connection_for(transaction),
         {:ok, result} <- adapter.status(credentials, provider_request(transaction)) do
      result
    else
      {:error, :not_found} ->
        %{
          status: :pending,
          message: "Penyedia tidak mengenal transaksi ini. Periksa di aplikasi penyedia."
        }

      {:error, :credentials} ->
        %{
          status: :pending,
          message:
            "Kredensial penyedia tidak bisa dibaca. Minta admin menghubungi pengelola Zahlungs."
        }

      {:error, _} ->
        %{status: :pending, message: "Belum ada jawaban penyedia"}
    end
  end

  @doc """
  The reconciliation page's fix for one row (`Services.Reconciliation`): asks
  the provider about the row's service again, whatever its status, and hands
  the answer to `apply_result/2` — a processing service is settled, a final
  one that the answer contradicts only goes to review. Unlike
  `check_status/1` it **never sends** a payment: a service never sent is
  `{:error, :not_sent}`.

  Returns the row worked out again from the service as it is now and the
  history row it had, or, when the provider's answer is final, that answer in
  its place (the history is not read again). Only for an admin (the role read from the
  database); a service outside the admin's organization raises
  `Ecto.NoResultsError`.
  """
  def recheck_row(%User{} = admin, %{ours: %Transaction{id: id}, theirs: theirs}) do
    if Accounts.admin?(Accounts.get_user!(admin.id)) do
      transaction =
        Repo.one!(from t in Transaction, where: t.id == ^id and t.store_id in ^Stores.store_ids())

      cond do
        transaction.source == "central" ->
          {:error, :central}

        transaction.channel != "api" ->
          {:error, :not_api}

        is_nil(transaction.sent_at) ->
          {:error, :not_sent}

        true ->
          theirs = ask_again(transaction, theirs)
          {:ok, Reconciliation.classify(Repo.get!(Transaction, id), theirs)}
      end
    else
      {:error, :not_admin}
    end
  end

  @doc false
  # Asks about a sent service, whatever its status, hands the answer to
  # `apply_result/2`, and returns the history row it leaves. Never sends. Enters
  # the organization of the service's store.
  def ask_again(%Transaction{sent_at: %NaiveDateTime{}} = transaction, theirs \\ nil) do
    result = provider_status(transaction)
    apply_result(transaction.id, result)
    answered_row(theirs, transaction, result)
  end

  # The provider's final answer stands for its history row; a pending one
  # leaves the row as it was.
  defp answered_row(theirs, transaction, %{status: status} = result)
       when status in [:success, :failed, :refunded] do
    row =
      theirs ||
        %{
          ref: transaction.ref_id,
          inquiry?: false,
          product_code: transaction.provider_code,
          customer_id: transaction.customer_ref,
          at: nil
        }

    # An answer that doesn't name the cost doesn't take back the history's.
    Map.merge(row, %{status: status, cost: Map.get(result, :actual_cost) || row[:cost]})
  end

  defp answered_row(theirs, _transaction, _pending), do: theirs

  @doc """
  One round of the status checker: every api service still processing, in
  any store or organization, that was never sent (sent now) or not asked about
  in the last #{@recheck_after} seconds (asked now). Returns how many it handled.
  """
  def check_pending(now \\ NaiveDateTime.utc_now()) do
    due = NaiveDateTime.add(now, -@recheck_after)

    ids =
      Repo.all(
        from t in Transaction,
          where:
            t.channel == "api" and t.status == "processing" and
              (is_nil(t.sent_at) or coalesce(t.last_checked_at, t.sent_at) < ^due),
          order_by: t.id,
          select: t.id
      )

    Enum.each(ids, &check_one/1)
    length(ids)
  end

  # A service that raises (an adapter meeting an answer it doesn't expect) is
  # logged and tried again next round; the others are still checked.
  defp check_one(id) do
    check_status(id)
  rescue
    error ->
      Logger.error("Status check of service #{id} failed: " <> Exception.message(error))
  end

  ## Callbacks (Fase 1)

  @doc """
  A provider's callback for the account with `token`: the adapter checks the
  signature with the account's credentials, the `ref_id` must be an api
  service of that account, and the result goes through `apply_result/2` — so a
  repeated or late callback changes nothing.

  Returns `{:ok, :applied | :already_final}` or
  `{:error, :unknown_account | :invalid_signature | :unknown_ref}`.
  """
  def handle_callback(token, params, headers) do
    with {:ok, account} <- callback_account(token),
         {:ok, ref_id, result} <-
           account |> Deposits.connection() |> verify_callback(params, headers),
         {:ok, transaction} <- account_transaction(account, ref_id) do
      case apply_result(transaction.id, result) do
        {:ok, %Transaction{}} -> {:ok, :applied}
        {:ok, :already_final} -> {:ok, :already_final}
      end
    end
  end

  @doc """
  A provider's callback without a token in the URL (Smart Biller
  Indonesia's): each adapter with `callback_ref/1` reads the ref from `params`;
  it must name an api service whose account uses that adapter; then the
  adapter checks the caller with that account's credentials, and the result
  goes through `apply_result/2`. Refs are unique across organizations, so the
  service is looked up in all of them, and its store's organization entered.

  Returns `{:ok, :applied | :already_final}` or
  `{:error, :unknown_ref | :invalid_signature}`.
  """
  def handle_ref_callback(params, headers) do
    Enum.find_value(ref_readers(), {:error, :unknown_ref}, fn {key, adapter} ->
      with {:ok, ref_id} <- adapter.callback_ref(params),
           {:ok, transaction} <- ref_transaction(ref_id, key) do
        settle_callback(transaction, params, headers)
      else
        _ -> nil
      end
    end)
  end

  defp ref_readers do
    for {key, adapter} <- Provider.adapters(),
        Code.ensure_loaded?(adapter) and function_exported?(adapter, :callback_ref, 1),
        do: {key, adapter}
  end

  defp ref_transaction(ref_id, adapter_key) when is_binary(ref_id) do
    with %Transaction{} = transaction <-
           Repo.one(from t in Transaction, where: t.ref_id == ^ref_id and t.channel == "api"),
         _ = enter_store_organization(transaction),
         ^adapter_key <- provider_key(transaction) do
      {:ok, transaction}
    else
      _ -> :error
    end
  end

  defp provider_key(%Transaction{source: "central"}), do: CentralServices.provider_key()

  defp provider_key(%Transaction{deposit_account_id: id}),
    do: Deposits.get_account!(id).provider

  defp settle_callback(transaction, params, headers) do
    case transaction |> connection_for() |> verify_callback(params, headers) do
      {:ok, ref_id, result} when ref_id == transaction.ref_id ->
        case apply_result(transaction.id, result) do
          {:ok, %Transaction{}} -> {:ok, :applied}
          {:ok, :already_final} -> {:ok, :already_final}
        end

      _ ->
        {:error, :invalid_signature}
    end
  end

  defp callback_account(token) do
    case Deposits.get_account_by_callback_token(token) do
      nil ->
        {:error, :unknown_account}

      account ->
        Repo.put_org_id(account.organization_id)
        {:ok, account}
    end
  end

  # Credentials that can't be read can't vouch for a signature either.
  defp verify_callback({:ok, adapter, credentials}, params, headers),
    do: adapter.verify_callback(credentials, params, headers)

  defp verify_callback({:error, :credentials}, _params, _headers),
    do: {:error, :invalid_signature}

  defp account_transaction(account, ref_id) when is_binary(ref_id) do
    case Repo.one(
           from t in Transaction,
             where:
               t.ref_id == ^ref_id and t.deposit_account_id == ^account.id and t.channel == "api"
         ) do
      nil -> {:error, :unknown_ref}
      transaction -> {:ok, transaction}
    end
  end

  defp account_transaction(_account, _ref_id), do: {:error, :unknown_ref}

  @doc "Subscribes to `{:service_changed, transaction_id}` for a store's services."
  def subscribe(store_id), do: Phoenix.PubSub.subscribe(Zahlungs.PubSub, topic(store_id))

  @doc """
  Subscribes to `{:selling_changed, organization_id}`: the platform operator
  changed the organization's source, a deposit account, or a store's account.
  """
  def subscribe_selling(organization_id),
    do: Phoenix.PubSub.subscribe(Zahlungs.PubSub, selling_topic(organization_id))

  @doc false
  # After the commit of such a change.
  def announce_selling(organization_id) do
    message = {:selling_changed, organization_id}
    Phoenix.PubSub.broadcast(Zahlungs.PubSub, selling_topic(organization_id), message)
  end

  defp selling_topic(organization_id), do: "services:selling:#{organization_id}"

  @central_topic "services:central"

  @doc false
  # After the commit of a change; also for `CentralDesk`.
  def broadcast(%Transaction{id: id, store_id: store_id} = transaction) do
    announce_wallet(transaction)

    if transaction.source == "central",
      do: Phoenix.PubSub.broadcast(Zahlungs.PubSub, @central_topic, {:service_changed, id})

    Phoenix.PubSub.broadcast(Zahlungs.PubSub, topic(store_id), {:service_changed, id})
  end

  @doc false
  # The same message for every central service, for the platform operator.
  def subscribe_central, do: Phoenix.PubSub.subscribe(Zahlungs.PubSub, @central_topic)

  defp topic(store_id), do: "services:store:#{store_id}"

  ## Results

  @doc """
  Marks a processing service done, with the token or serial number from the
  provider's app (optional). See `mark_failed/3` for who may mark and what is
  refused.
  """
  def mark_success(%Transaction{} = transaction, %User{} = user, token_sn) do
    resolve(transaction, user, %{status: "success", token_sn: token_sn})
  end

  @doc """
  Marks a processing service failed; the reason is required and the money goes
  back to the customer.

  Only the cashier who recorded it, or an admin, may mark a service. The row is
  locked and its status read from the database, so a stale struct (another tab)
  can't mark it a second time. Returns `{:ok, transaction}` or
  `{:error, :forbidden | :not_processing | changeset}`.
  """
  def mark_failed(%Transaction{} = transaction, %User{} = user, reason) do
    resolve(transaction, user, %{status: "failed", failure_reason: reason})
  end

  defp resolve(%Transaction{id: id}, user, attrs) do
    Repo.transaction(fn ->
      locked = Repo.one!(from t in Transaction, where: t.id == ^id, lock: "FOR UPDATE")

      case apply_mark(locked, user, attrs) do
        {:ok, transaction} -> transaction
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  # `locked` is the row as the database has it, under its lock.
  defp apply_mark(locked, user, attrs) do
    cond do
      locked.source == "central" ->
        {:error, :central}

      locked.channel == "api" and not (user.role == "admin" and awaiting_too_long?(locked)) ->
        {:error, :not_manual}

      locked.user_id != user.id and user.role != "admin" ->
        {:error, :forbidden}

      locked.status != "processing" ->
        {:error, :not_processing}

      true ->
        locked
        |> Transaction.resolve_changeset(attrs)
        |> Ecto.Changeset.change(resolved_by_id: user.id, resolved_at: now())
        |> Repo.update()
    end
  end

  @settle_by_hand_after 10 * 60

  @doc "How long, in seconds, an api service waits before it counts as waiting too long."
  def settle_by_hand_after, do: @settle_by_hand_after

  @doc """
  Whether an api service has waited for the provider so long (#{div(@settle_by_hand_after, 60)}
  minutes since it was recorded) that an admin may mark it by hand, after
  looking it up in the provider's own app. A failure marked so goes to "Perlu
  dikembalikan" like any other.
  """
  def awaiting_too_long?(transaction, now \\ NaiveDateTime.utc_now())

  def awaiting_too_long?(%Transaction{channel: "api", status: "processing"} = transaction, now),
    do: NaiveDateTime.diff(now, transaction.inserted_at) >= @settle_by_hand_after

  def awaiting_too_long?(_transaction, _now), do: false

  ## Brand prefixes

  @doc """
  The mobile number prefixes of each brand, as `%{brand => [prefix]}` with
  every brand of `Brand.keys/0` (an empty list for one without), each list in
  order. Kept by the platform operator for every organization.
  """
  def brand_prefixes do
    empty = Map.new(Brand.keys(), &{&1, []})

    from(p in BrandPrefix, order_by: [desc: p.prefix], select: {p.brand, p.prefix})
    |> Repo.all()
    |> Enum.reduce(empty, fn {brand, prefix}, acc ->
      if Map.has_key?(acc, brand), do: Map.update!(acc, brand, &[prefix | &1]), else: acc
    end)
  end

  @doc """
  Replaces every brand's prefixes with the ones typed in `params`
  (`%{brand => "0811, 0812"}`, separated by commas, semicolons or spaces); a
  brand left out has none. Each prefix is four digits starting with `08` and
  belongs to one brand. `{:error, %{brand => message}}` saves nothing.
  """
  def save_brand_prefixes(params) when is_map(params) do
    prefixes = Map.new(Brand.keys(), &{&1, parse_prefixes(params[&1])})
    errors = prefix_errors(prefixes)

    if errors == %{}, do: replace_prefixes(prefixes), else: {:error, errors}
  end

  @doc "Puts the default prefixes (`Brand.default_prefixes/0`) back."
  def reset_brand_prefixes do
    defaults = Brand.default_prefixes()
    replace_prefixes(Map.new(Brand.keys(), &{&1, Map.get(defaults, &1, [])}))
  end

  defp parse_prefixes(text) when is_binary(text) do
    text |> String.split(~r/[\s,;]+/, trim: true) |> Enum.uniq() |> Enum.sort()
  end

  defp parse_prefixes(_text), do: []

  defp prefix_errors(prefixes) do
    owners =
      for {brand, list} <- prefixes, prefix <- list, reduce: %{} do
        acc -> Map.update(acc, prefix, [brand], &(&1 ++ [brand]))
      end

    for {brand, list} <- prefixes,
        message = prefix_message(brand, list, owners),
        into: %{},
        do: {brand, message}
  end

  defp prefix_message(brand, list, owners) do
    wrong = Enum.reject(list, &Regex.match?(~r/\A08\d{2}\z/, &1))

    shared =
      for prefix <- list, others = owners[prefix] -- [brand], others != [] do
        "#{prefix} juga ada di #{Enum.map_join(others, ", ", &Brand.label/1)}."
      end

    wrong_message = if wrong != [], do: ["Bukan awalan 4 angka 08xx: #{Enum.join(wrong, ", ")}."]

    case (wrong_message || []) ++ shared do
      [] -> nil
      messages -> Enum.join(messages, " ")
    end
  end

  defp replace_prefixes(prefixes) do
    now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)

    rows =
      for {brand, list} <- prefixes, prefix <- list do
        %{brand: brand, prefix: prefix, inserted_at: now, updated_at: now}
      end

    Repo.transaction(fn ->
      Repo.delete_all(BrandPrefix)
      Repo.insert_all(BrandPrefix, rows)
      brand_prefixes()
    end)
  end

  ## Vendor catalog

  @catalog_results 30

  @doc """
  The organization's first active api deposit account whose provider has a
  catalog (`Provider` `catalog/1`), or `nil`.
  """
  def catalog_account do
    Enum.find(Deposits.list_active_accounts(), &(Deposits.api?(&1) and catalog_adapter(&1)))
  end

  defp catalog_adapter(%Deposits.Account{provider: key}), do: catalog_adapter(key)

  defp catalog_adapter(key) do
    case Provider.adapter(key) do
      {:ok, adapter} ->
        if Code.ensure_loaded?(adapter) and function_exported?(adapter, :catalog, 1),
          do: adapter

      :error ->
        nil
    end
  end

  @doc """
  The provider's products whose name or code holds every word of `query`
  (case aside), at most #{@catalog_results}. The catalog is kept in memory for a while
  (`Zahlungs.Services.CatalogCache`), never stored.
  """
  def search_catalog(%Deposits.Account{provider: key}, query),
    do: search_provider_catalog(key, query)

  @doc "`search_catalog/2` by the provider's key: the catalog needs no account."
  def search_provider_catalog(key, query) do
    words = query |> to_string() |> String.downcase() |> String.split(~r/\s+/, trim: true)

    with adapter when adapter != nil <- catalog_adapter(key),
         {:ok, items} <- CatalogCache.fetch(key, fn -> adapter.catalog([]) end) do
      {:ok, items |> Enum.filter(&catalog_match?(&1, words)) |> Enum.take(@catalog_results)}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp catalog_match?(item, words) do
    text = String.downcase("#{item.name} #{item.code}")
    Enum.all?(words, &String.contains?(text, &1))
  end

  @doc """
  What refreshing the products from the provider would change, saving
  nothing: for each product with a vendor code the provider answered about,
  `%{product, old_cost, new_cost, new_price, vendor_price, status}`. A bill's
  cost isn't the vendor's price, so only its status changes.
  """
  def price_update(%Deposits.Account{} = account) do
    products = Enum.reject(list_products(), &blank_code?/1)
    codes = products |> Enum.map(& &1.provider_code) |> Enum.uniq()

    with {:ok, adapter, credentials} <- Deposits.provider(account),
         true <- Code.ensure_loaded?(adapter) and function_exported?(adapter, :prices, 2),
         {:ok, prices} <- adapter.prices(credentials, codes) do
      rows =
        for product <- products,
            info = prices[product.provider_code],
            info != nil,
            do: price_row(product, info)

      {:ok, rows}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp price_row(product, info) do
    new_cost =
      if Product.bill?(product) or is_nil(info.price), do: product.cost, else: info.price

    new_price =
      case price_for(%{product | cost: new_cost}, nil) do
        {:ok, %{price: price}} -> price
        {:error, _bill} -> nil
      end

    %{
      product: product,
      old_cost: product.cost,
      new_cost: new_cost,
      new_price: new_price,
      vendor_price: info.price,
      status: info.status
    }
  end

  @doc "Saves the rows of `price_update/1`, in one transaction. Returns `{:ok, count}`."
  def apply_price_update(%Deposits.Account{}, rows) do
    checked_at = now()

    Repo.transaction(fn ->
      Enum.each(rows, fn row ->
        row.product
        |> Ecto.Changeset.change(
          cost: row.new_cost,
          provider_price: row.vendor_price,
          provider_status: row.status,
          provider_checked_at: checked_at
        )
        |> Repo.update!()
      end)

      length(rows)
    end)
  end

  ## Reviews

  @doc """
  An admin decides about an answer that contradicted a final status (see
  `apply_result/2`). `:keep` leaves the status and drops the flag; `:refund`
  (a success the provider took back) fails it, so its money waits under
  "Perlu dikembalikan" and stops counting against the deposit; `:success` (a
  failure the provider says went through, not refunded yet) makes it a
  success, counting against the deposit again. Locks the row. While in review
  a failure is not refunded (`confirm_refund/2` → `{:error, :in_review}`).

  Returns `{:ok, transaction}` or `{:error, :forbidden | :not_in_review |
  :central}`, the last for a central service: that is the platform operator's
  to decide, for it moves the organization's prepaid balance.
  """
  def resolve_review(%Transaction{id: id}, %User{role: "admin"} = admin, decision)
      when decision in [:keep, :refund, :success] do
    fn ->
      case review(lock_transaction(id), admin, decision) do
        {:ok, transaction} -> transaction
        {:error, reason} -> Repo.rollback(reason)
      end
    end
    |> Repo.transaction()
    |> tap(fn
      {:ok, transaction} -> broadcast(transaction)
      _ -> :ok
    end)
  end

  def resolve_review(%Transaction{}, %User{}, _decision), do: {:error, :forbidden}

  defp review(%Transaction{source: "central"}, _admin, _decision), do: {:error, :central}

  defp review(transaction, admin, decision),
    do: transaction |> Settling.review(admin, decision) |> save_settled()

  defp save_settled({:ok, changeset}), do: Repo.update(changeset)
  defp save_settled(error), do: error

  ## Corrections

  @doc """
  An admin turns a service's final status round: `"failed"` (a success the
  customer didn't get: its money then waits to go back, as in
  `Transaction.awaiting_refund?/1`) or `"success"` (a failure that was served,
  only while its money hasn't gone back; `opts[:token_sn]` fills the SN). The
  same changes as `resolve_review/3`, plus who corrected it, when and why
  (`reason`, 1–#{Settling.reason_max()} characters). The provider is neither
  asked nor told. Locks the row and checks it again there.

  The role is read from the database; a service outside the admin's
  organization raises `Ecto.NoResultsError`. Returns `{:ok, transaction}` or
  `{:error, :not_admin | :not_final | :same_status | :refunded | :in_review |
  :reason_required | :invalid_token_sn | :central}` (as in
  `resolve_review/3`), changing nothing.
  """
  def correct_status(%User{} = admin, %Transaction{id: id}, to, reason, opts \\ [])
      when to in ["failed", "success"] do
    with :ok <- check_correcting_admin(admin),
         %Transaction{} <-
           Repo.one!(
             from t in Transaction, where: t.id == ^id and t.store_id in ^Stores.store_ids()
           ),
         {:ok, reason} <- Settling.reason(reason),
         {:ok, token_sn} <- Settling.token_sn(opts[:token_sn]) do
      fn -> correct_locked(id, admin, to, reason, token_sn) end
      |> Repo.transaction()
      |> tap(fn
        {:ok, transaction} -> broadcast(transaction)
        _ -> :ok
      end)
    end
  end

  @doc "Whether an admin may correct this service's status now (`correct_status/5`)."
  def correctable?(%Transaction{source: "central"}), do: false
  def correctable?(%Transaction{review_reason: reason}) when is_binary(reason), do: false
  def correctable?(%Transaction{status: "success"}), do: true
  def correctable?(%Transaction{} = transaction), do: Transaction.awaiting_refund?(transaction)

  defp correct_locked(id, admin, to, reason, token_sn) do
    case correct(lock_transaction(id), admin, to, reason, token_sn) do
      {:ok, transaction} -> transaction
      {:error, error} -> Repo.rollback(error)
    end
  end

  defp check_correcting_admin(admin) do
    if Accounts.admin?(Accounts.get_user!(admin.id)), do: :ok, else: {:error, :not_admin}
  end

  defp correct(%Transaction{source: "central"}, _admin, _to, _reason, _sn),
    do: {:error, :central}

  defp correct(transaction, admin, to, reason, sn),
    do: transaction |> Settling.correct(admin, to, reason, sn) |> save_settled()

  @doc "A service of a deposit account; another account's raises `Ecto.NoResultsError`."
  def get_account_transaction!(%Deposits.Account{id: account_id}, id) do
    Repo.one!(from t in Transaction, where: t.id == ^id and t.deposit_account_id == ^account_id)
  end

  @doc "The services of a deposit account waiting for an admin's review, newest first."
  def list_in_review(%Deposits.Account{id: account_id}) do
    Repo.all(
      from t in Transaction,
        where: t.deposit_account_id == ^account_id and not is_nil(t.review_reason),
        order_by: [desc: t.updated_at, desc: t.id]
    )
  end

  ## Reading

  @doc "Gets a service of the scope's store(s); another store's raises `Ecto.NoResultsError`."
  def get_transaction!(%Scope{} = scope, id), do: Repo.one!(transaction_query(scope, id))

  @doc "Like `get_transaction!/2`, but `nil` for a service the scope can't see."
  def get_transaction(%Scope{} = scope, id), do: Repo.one(transaction_query(scope, id))

  defp transaction_query(scope, id),
    do: from(t in for_store(Transaction, scope), where: t.id == ^id, preload: [:store, :user])

  @doc """
  The services of the scope's store(s), whoever recorded them and whatever
  their status, newest first, with who recorded them and where.

  Options: `:date_from` / `:date_to` (local days of the scope's store),
  `:status`, `:category`, `:search` (part of the number or of the code),
  `:limit` / `:offset`.
  """
  def list_transactions(%Scope{} = scope, opts \\ []) do
    scope
    |> transactions_query(opts)
    |> order_by([t], desc: t.inserted_at, desc: t.id)
    |> page(opts[:limit], opts[:offset])
    |> preload([:store, :user, :corrected_by])
    |> Repo.all()
  end

  @doc "Counts the services `list_transactions/2` lists with the same filters."
  def count_transactions(%Scope{} = scope, opts \\ []) do
    scope |> transactions_query(opts) |> Repo.aggregate(:count)
  end

  defp transactions_query(scope, opts) do
    Transaction
    |> for_store(scope)
    |> on_days(opts[:date_from], opts[:date_to], scope)
    |> transaction_is(:status, opts[:status])
    |> transaction_is(:category, opts[:category])
    |> search_transactions(opts[:search])
  end

  defp on_days(query, %Date{} = date_from, %Date{} = date_to, scope) do
    {start, finish} = LocalTime.day_range(date_from, date_to, scope.store)
    where(query, [t], t.inserted_at >= ^start and t.inserted_at <= ^finish)
  end

  defp on_days(query, _date_from, _date_to, _scope), do: query

  defp transaction_is(query, _field, value) when value in [nil, ""], do: query
  defp transaction_is(query, field, value), do: where(query, [t], field(t, ^field) == ^value)

  # A number is matched as it is stored, without what people type between the
  # digits (see Transaction.record_changeset/2); a code as it is typed.
  @doc false
  def search_transactions(query, nil), do: query

  def search_transactions(query, text) do
    case String.trim(text) do
      "" ->
        query

      term ->
        number = like_pattern(String.replace(term, ~r/[\s\-\.\+]/, ""))
        code = like_pattern(term)
        where(query, [t], like(t.customer_ref, ^number) or like(t.code, ^code))
    end
  end

  # What is typed is text, not a pattern.
  defp like_pattern(text), do: "%" <> String.replace(text, ~r/[\\%_]/, "\\\\\\0") <> "%"

  @doc "The services recorded on a shift, newest first."
  def list_shift_transactions(%Shift{id: shift_id}) do
    Repo.all(
      from t in Transaction,
        where: t.shift_id == ^shift_id,
        order_by: [desc: t.inserted_at, desc: t.id]
    )
  end

  @doc """
  What a shift's services add up to: `count`, `total` and `cash_total` (the
  cash that went into the drawer). Processing and successful services count —
  the money was taken. A failed manual service doesn't — it was handed back
  when marked. A failed api service counts until its refund is confirmed from
  this shift's drawer; one refunded from another drawer (a later shift, a
  colleague's) keeps counting here, flagged `failed_after_shift_close`, and is
  a `refund` cash-out there (see `confirm_refund/2`).
  """
  def shift_totals(%Shift{id: shift_id}) do
    in_drawer =
      dynamic(
        [t],
        t.shift_id == ^shift_id and
          (t.status in ["processing", "success"] or
             (t.status == "failed" and t.failed_after_shift_close) or
             ^Transaction.awaiting_refund())
      )

    row =
      Repo.one(
        from t in Transaction,
          where: ^in_drawer,
          select: %{
            count: count(t.id),
            total: coalesce(sum(t.price), 0),
            cash_total:
              coalesce(
                sum(
                  fragment("CASE WHEN ? = 'cash' THEN ? ELSE 0 END", t.payment_method, t.price)
                ),
                0
              )
          }
      )

    %{count: row.count, total: to_decimal(row.total), cash_total: to_decimal(row.cash_total)}
  end

  @doc """
  What services have taken out of a deposit account: the cost of those
  processing (the provider has charged) and successful. Failed ones are
  refunded by the provider and don't count.
  """
  def deposit_used(%Zahlungs.Deposits.Account{id: account_id}) do
    from(t in Transaction,
      where: t.deposit_account_id == ^account_id and t.status in ["processing", "success"],
      select: coalesce(sum(t.cost), 0)
    )
    |> Repo.one()
    |> to_decimal()
  end

  ## Report

  @doc """
  The services of the scope's store(s) between two shop-local dates
  (inclusive): how many succeeded and failed, and for the successful ones the
  value (what customers paid), the cost and the margin — in total and per
  category.
  """
  def report(%Scope{} = scope, %Date{} = date_from, %Date{} = date_to) do
    {start, finish} = LocalTime.day_range(date_from, date_to, scope.store)

    in_range =
      from t in for_store(Transaction, scope),
        where: t.inserted_at >= ^start and t.inserted_at <= ^finish

    by_category =
      Repo.all(
        from t in in_range,
          where: t.status == "success",
          group_by: t.category,
          order_by: t.category,
          select: %{
            category: t.category,
            count: count(t.id),
            value: coalesce(sum(t.price), 0),
            cost: coalesce(sum(t.cost), 0)
          }
      )
      |> Enum.map(fn row ->
        value = to_decimal(row.value)
        cost = to_decimal(row.cost)
        %{row | value: value, cost: cost} |> Map.put(:margin, Decimal.sub(value, cost))
      end)

    value = sum_of(by_category, :value)
    cost = sum_of(by_category, :cost)
    margin = Decimal.sub(value, cost)
    commission = Commissions.total(in_range)

    %{
      success_count: Enum.sum(Enum.map(by_category, & &1.count)),
      failed_count: Repo.aggregate(where(in_range, [t], t.status == "failed"), :count),
      value: value,
      cost: cost,
      margin: margin,
      commission: commission,
      net_margin: Decimal.sub(margin, commission),
      by_category: by_category
    }
  end

  defp sum_of(rows, key),
    do: Enum.reduce(rows, Decimal.new(0), &Decimal.add(&2, Map.fetch!(&1, key)))

  @doc """
  How many manual services of a shift are still processing: those hold the
  shift open (an api service pending at the provider doesn't).
  """
  def count_blocking_close(%Shift{id: shift_id}) do
    Repo.aggregate(
      from(t in Transaction,
        where: t.shift_id == ^shift_id and t.status == "processing" and t.channel == "manual"
      ),
      :count
    )
  end

  ## Refunds (Fase 1)

  @doc """
  The services of the scope's store(s) whose money is waiting to go back to
  the customer (`Transaction.awaiting_refund?/1`), except those in review.
  """
  def list_refunds_due(%Scope{} = scope) do
    Repo.all(
      from t in for_store(Transaction, scope),
        where: ^dynamic([t], ^Transaction.awaiting_refund() and is_nil(t.review_reason)),
        order_by: [desc: t.resolved_at, desc: t.id]
    )
  end

  @doc """
  How many services of the scope's store(s) wait for an admin's review. A
  central one waits for the platform operator's, so it isn't counted.
  """
  def count_in_review(%Scope{} = scope) do
    Repo.aggregate(
      from(t in for_store(Transaction, scope),
        where: not is_nil(t.review_reason) and t.source == "own"
      ),
      :count
    )
  end

  @doc """
  A cashier confirms the money of a service waiting for it
  (`Transaction.awaiting_refund?/1`) went back to the customer, on their open shift in the service's store. Cash refunded on the
  service's own shift simply leaves that drawer (the shift stops counting it).
  Cash refunded on any other shift — a later one, or a colleague's — is booked
  as a `refund` cash-out there, and the service keeps counting in its own
  shift (`failed_after_shift_close`). Non-cash is refunded the way it was
  paid, never from a drawer.

  Returns `{:ok, transaction}` or
  `{:error, :not_refundable | :in_review | :no_open_shift | :other_store}`.
  """
  def confirm_refund(%Transaction{id: id}, %User{} = user) do
    Repo.put_org_id(user.organization_id)

    fn ->
      case refund(lock_transaction(id), user) do
        {:ok, transaction} -> transaction
        {:error, reason} -> Repo.rollback(reason)
      end
    end
    |> Repo.transaction()
    |> tap(fn
      {:ok, transaction} -> broadcast(transaction)
      _ -> :ok
    end)
  end

  # The provider may have served it after all: an admin decides first.
  defp refund(%Transaction{review_reason: reason}, _user) when is_binary(reason),
    do: {:error, :in_review}

  defp refund(%Transaction{} = transaction, user) do
    if Transaction.awaiting_refund?(transaction),
      do: refund_on_shift(transaction, user),
      else: {:error, :not_refundable}
  end

  defp refund_on_shift(transaction, user) do
    with {:ok, shift} <- Shifts.lock_current_shift(user),
         :ok <- same_store(shift, transaction),
         {:ok, changes} <- refund_from_drawer(shift, transaction) do
      transaction
      |> Ecto.Changeset.change([refunded_at: now(), refunded_by_id: user.id] ++ changes)
      |> Repo.update()
    end
  end

  defp same_store(%Shift{store_id: store_id}, %Transaction{store_id: store_id}), do: :ok
  defp same_store(_shift, _transaction), do: {:error, :other_store}

  defp refund_from_drawer(%Shift{id: shift_id}, %Transaction{shift_id: shift_id}), do: {:ok, []}

  defp refund_from_drawer(shift, %Transaction{payment_method: "cash"} = transaction) do
    case Shifts.add_cash_movement(shift, %{
           category: "refund",
           amount: transaction.price,
           note: "Refund #{transaction.code}"
         }) do
      {:ok, _movement} -> {:ok, [failed_after_shift_close: true]}
      {:error, reason} -> {:error, reason}
    end
  end

  defp refund_from_drawer(_shift, _transaction), do: {:ok, []}

  @doc "How many services of a shift are still processing."
  def count_processing(%Shift{id: shift_id}) do
    Repo.aggregate(
      from(t in Transaction, where: t.shift_id == ^shift_id and t.status == "processing"),
      :count
    )
  end

  defp for_store(query, scope) do
    case Scope.store_id(scope) do
      nil -> where(query, [t], t.store_id in ^Stores.store_ids())
      store_id -> where(query, [t], t.store_id == ^store_id)
    end
  end

  defp now, do: NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)

  # Active and not deleted: a screen left open may still offer one that isn't.
  defp find_sellable(id, "central"), do: CentralCatalog.get_sellable(id, "central")

  defp find_sellable(id, own) do
    CentralCatalog.get_sellable(id, own) ||
      [active: true] |> products_query() |> where([p], p.id == ^id) |> Repo.one()
  end

  defp sellable_product(id, source) do
    with {id, ""} <- Integer.parse(to_string(id)),
         %Product{} = product <- find_sellable(id, source) do
      {:ok, product}
    else
      _ -> {:error, :product_unavailable}
    end
  end

  # A price changed while the screen was open must not be charged silently: the
  # cashier quoted, and gave change for, the old one.
  defp check_quoted_price(quoted, _price) when quoted in [nil, ""], do: :ok

  defp check_quoted_price(quoted, price) do
    if Decimal.equal?(to_decimal(quoted), price), do: :ok, else: {:error, :price_changed}
  end

  defp bill_amount(product, attrs) do
    if Product.bill?(product), do: to_decimal(attrs["bill_amount"])
  end

  # Cash must cover the price and may produce change; other methods are paid
  # for the exact price.
  defp settle(attrs, price) do
    case attrs["payment_method"] do
      method when method in [nil, "", "cash"] ->
        paid = to_decimal(attrs["amount_paid"])

        if Decimal.lt?(paid, price),
          do: {:error, :insufficient_payment},
          else: {:ok, %{method: "cash", amount_paid: paid, change_due: Decimal.sub(paid, price)}}

      method ->
        {:ok, %{method: method, amount_paid: price, change_due: Decimal.new(0)}}
    end
  end

  # Store code + LYN + store-local timestamp + random hex, like a sale's INV code.
  defp generate_code(store) do
    ts = Calendar.strftime(LocalTime.now(store), "%y%m%d%H%M%S")
    "#{store.code}-LYN#{ts}#{Base.encode16(:crypto.strong_rand_bytes(2))}"
  end

  # A bill's admin fee is per sheet (month); a percent is of the whole bill.
  defp bill_margin(%Product{margin_type: "percent"} = product, bill, _sheets),
    do: margin(product, bill)

  defp bill_margin(%Product{margin_value: fee}, _bill, sheets), do: Decimal.mult(fee, sheets)

  defp margin(%Product{margin_type: type, margin_value: value}, base),
    do: Pricing.margin(type, value, base)

  defp rounded(%Product{price_rounding: step}, price), do: Pricing.round_up(price, step)

  defp to_decimal(nil), do: Decimal.new(0)
  defp to_decimal(%Decimal{} = d), do: d
  defp to_decimal(value) when is_integer(value), do: Decimal.new(value)

  defp to_decimal(value) when is_binary(value) do
    case Decimal.parse(String.trim(value)) do
      {d, ""} -> d
      _ -> Decimal.new(0)
    end
  end
end
