defmodule Zahlungs.CentralServices do
  @moduledoc """
  Central services, stages 2 and 3 (specs
  `docs/superpowers/specs/2026-12-23-layanan-pusat-design.md` and
  `2026-12-23-jual-layanan-pusat-design.md`): the platform operator's one
  account at the provider, one list of products with the price an organization
  pays ("harga usaha"), and which organizations sell them (`source/1`).

  Every function that takes an acting user refuses anyone but the platform
  operator, by the role in the database (`{:error, :not_platform_admin}`). The
  others are for `Zahlungs.Services`: they check nobody, and what they return
  (cost, credentials) must not reach an organization.
  """

  import Ecto.Query, warn: false

  alias Zahlungs.{Accounts, Deposits, Repo, Services, ServiceWallets}
  alias Zahlungs.Accounts.User
  alias Zahlungs.CentralServices.{Account, Product, ProviderBalance}
  alias Zahlungs.Deposits.Credentials
  alias Zahlungs.Organizations.Organization
  alias Zahlungs.Services.{Pricing, ProductLinks, Provider}

  # What saving the account overwrites; the rest of its row stays.
  @replaced ~w(provider credentials balance balance_checked_at balance_failing_since
               balance_error updated_at)a

  ## The account

  @doc "The account, `{:ok, account | nil}`."
  def get_account(%User{} = operator) do
    with :ok <- check_operator(operator), do: {:ok, Repo.get(Account, 1)}
  end

  @doc """
  Saves the account: `"provider"` and `"credentials"` (a map; a blank one keeps
  what is stored for that provider). `{:ok, account}` or `{:error, changeset}`.
  The balance last seen is forgotten, as it may be another account's; the limit
  of `Zahlungs.CentralServices.ProviderBalance` stays.
  """
  def save_account(%User{} = operator, attrs) do
    with {:ok, stored} <- get_account(operator),
         {:ok, account} <-
           stored
           |> Account.changeset(attrs)
           |> Repo.insert(on_conflict: {:replace, @replaced}, conflict_target: []) do
      ProviderBalance.announce()
      {:ok, account}
    end
  end

  @doc "The adapter and the decrypted credentials, or `{:error, :credentials}`."
  def connection(%Account{provider: key, credentials: encrypted}) do
    with {:ok, adapter} <- Provider.adapter(key),
         {:ok, credentials} <- Credentials.decrypt(encrypted) do
      {:ok, adapter, credentials}
    else
      _ -> {:error, :credentials}
    end
  end

  @doc """
  `connection/1` of the operator's account, for sending a service and hearing
  about it: background work, without an acting user.
  """
  def provider_connection do
    case Repo.get(Account, 1) do
      nil -> {:error, :credentials}
      account -> connection(account)
    end
  end

  @doc "The key of the operator's provider, or nil without an account; also for background work."
  def provider_key, do: Repo.one(from a in Account, where: a.id == 1, select: a.provider)

  @doc "The stored credentials that aren't secret (SBI: the member ID)."
  def public_values(%Account{} = account) do
    public = for {key, _label, :text} <- Deposits.credential_fields(account.provider), do: key

    case connection(account) do
      {:ok, _adapter, credentials} -> Map.take(credentials, public)
      {:error, :credentials} -> %{}
    end
  end

  ## Which organizations use it

  @doc """
  Whose services the organization sells now, from the database: `"own"` (its
  deposit accounts) or `"central"`. A service already recorded keeps the source
  on its own row.
  """
  def source(organization_id),
    do:
      Repo.one(from o in Organization, where: o.id == ^organization_id, select: o.service_source)

  @doc """
  `source/1` inside a transaction that records by it: `set_source/3` waits for
  that transaction to end.
  """
  def lock_source(organization_id) do
    Repo.one(
      from o in Organization,
        where: o.id == ^organization_id,
        select: o.service_source,
        lock: "LOCK IN SHARE MODE"
    )
  end

  @doc """
  Switches an organization to `"central"` or back to `"own"`, noting who and
  when; the source it already has changes nothing. `{:ok, organization}` or
  `{:error, :not_platform_admin | :not_found | :invalid | :no_account}`, the last
  for central without the operator's account.
  """
  def set_source(%User{} = operator, organization_id, source) when source in ["own", "central"] do
    with {:ok, account} <- get_account(operator),
         {:ok, organization} <- ServiceWallets.get_organization(operator, organization_id),
         :ok <- if(source == "central" and is_nil(account), do: {:error, :no_account}, else: :ok),
         {:ok, {before, organization}} <- lock_and_switch(organization, source, operator) do
      if before != source do
        Services.announce_selling(organization.id)
        ProviderBalance.announce()
      end

      {:ok, organization}
    end
  end

  def set_source(%User{} = operator, _organization_id, _source) do
    with :ok <- check_operator(operator), do: {:error, :invalid}
  end

  defp lock_and_switch(%Organization{id: id}, source, operator) do
    Repo.transaction(fn ->
      organization = Repo.one!(from o in Organization, where: o.id == ^id, lock: "FOR UPDATE")
      {organization.service_source, switch(organization, source, operator)}
    end)
  end

  defp switch(%Organization{service_source: source} = organization, source, _operator),
    do: organization

  defp switch(organization, source, operator) do
    organization
    |> Ecto.Changeset.change(
      service_source: source,
      service_source_at: NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second),
      service_source_by_id: operator.id
    )
    |> Repo.update!()
  end

  @doc "How many active organizations are on central services."
  def count_organizations(%User{} = operator) do
    with :ok <- check_operator(operator) do
      query =
        from o in Organization, where: o.status == "active" and o.service_source == "central"

      {:ok, Repo.aggregate(query, :count)}
    end
  end

  ## The default margin

  @doc """
  What an organization on central services adds to harga usaha on the products
  its admin hasn't set, a bill's per month; nil while the operator set none, and
  then those aren't sold (`Services.CentralCatalog`).
  """
  def default_margin, do: Repo.one(from a in Account, where: a.id == 1, select: a.default_margin)

  @doc "Checks an amount for `set_default_margin/2`, saving nothing: a changeset."
  def change_default_margin(amount),
    do: Account.default_margin_changeset(%Account{}, %{default_margin: amount})

  @doc """
  Sets it for every organization at once: whole rupiah from 0 to 100.000, blank
  or nil for none. `{:ok, account}`, `{:error, :not_platform_admin | :no_account}`
  or a changeset.
  """
  def set_default_margin(%User{} = operator, amount) do
    case get_account(operator) do
      {:ok, nil} ->
        {:error, :no_account}

      {:ok, account} ->
        account |> Account.default_margin_changeset(%{default_margin: amount}) |> Repo.update()

      error ->
        error
    end
  end

  ## Harga usaha

  @doc """
  What an organization pays for the product: cost + margin, rounded up; nil
  for a bill (see `business_bill_price/3`).
  """
  def business_price(%Product{} = product) do
    unless Product.bill?(product) do
      product.margin_type
      |> Pricing.margin(product.margin_value, product.cost)
      |> Decimal.add(product.cost)
      |> Pricing.round_up(product.price_rounding)
    end
  end

  @doc "What an organization pays for a bill: the provider's total + the fee per month, rounded up."
  def business_bill_price(%Product{} = product, provider_total, months) do
    product.margin_value
    |> Decimal.mult(months)
    |> Decimal.add(provider_total)
    |> Pricing.round_up(product.price_rounding)
  end

  ## Products

  @doc """
  The products by name, `{:ok, products}`. Options: `:category`, `:search` (part of
  the name or code), `:limit` and `:offset`.
  """
  def list_products(%User{} = operator, opts \\ []) do
    with :ok <- check_operator(operator) do
      {:ok,
       opts
       |> products_query()
       |> order_by([p], [p.name, p.id])
       |> page(opts[:limit], opts[:offset])
       |> Repo.all()}
    end
  end

  @doc "How many products `list_products/2` has with the same filters."
  def count_products(%User{} = operator, opts \\ []) do
    with :ok <- check_operator(operator),
         do: {:ok, opts |> products_query() |> Repo.aggregate(:count)}
  end

  defp products_query(opts),
    do: Product |> in_category(opts[:category]) |> matching(String.trim(opts[:search] || ""))

  defp in_category(query, category) when category in [nil, ""], do: query
  defp in_category(query, category), do: where(query, [p], p.category == ^category)

  defp matching(query, ""), do: query

  # The text is literal: % and _ too.
  defp matching(query, text) do
    pattern = "%" <> String.replace(text, ~r/[\\%_]/, "\\\\\\0") <> "%"
    where(query, [p], like(p.name, ^pattern) or like(p.provider_code, ^pattern))
  end

  defp page(query, nil, _offset), do: query
  defp page(query, limit, offset), do: query |> limit(^limit) |> offset(^(offset || 0))

  def get_product(%User{} = operator, id) do
    with :ok <- check_operator(operator) do
      case Repo.get(Product, id) do
        nil -> {:error, :not_found}
        product -> {:ok, product}
      end
    end
  end

  def change_product(%Product{} = product, attrs \\ %{}), do: Product.changeset(product, attrs)

  @doc """
  Adds a product. The organizations' typed products of its code follow it from
  now on (`Services.ProductLinks`), as after a change of its code or when it is
  turned on.
  """
  def create_product(%User{} = operator, attrs) do
    with :ok <- check_operator(operator) do
      Repo.retry_transaction(fn ->
        %Product{} |> Product.changeset(attrs) |> Repo.insert() |> linked_or_rollback()
      end)
    end
  end

  defp linked_or_rollback({:ok, product}) do
    ProductLinks.link(product)
    product
  end

  defp linked_or_rollback({:error, changeset}), do: Repo.rollback(changeset)

  @doc """
  Changes a product. Once an organization has priced it, a bill stays one and
  another product never becomes one: their margins are kept in other fields, so
  it would be sold with a fee of Rp 0.
  """
  def update_product(%User{} = operator, %Product{} = product, attrs) do
    with :ok <- check_operator(operator) do
      Repo.retry_transaction(fn -> update_locked(product, attrs) end)
    end
  end

  # The row as it is now, not as the form was opened: what follows it depends on
  # its code and on whether it is offered. An organization pricing it waits.
  defp update_locked(%{id: id} = product, attrs) do
    case Repo.one(from p in Product, where: p.id == ^id, lock: "FOR UPDATE") do
      nil ->
        product
        |> Product.changeset(attrs)
        |> Ecto.Changeset.add_error(:name, "produk ini sudah dihapus")
        |> Map.put(:action, :update)
        |> Repo.rollback()

      current ->
        current
        |> Product.changeset(attrs)
        |> keep_bill_or_not(current)
        |> Repo.update()
        |> linked_or_rollback()
    end
  end

  defp keep_bill_or_not(changeset, product) do
    bill? = Product.bill?(Ecto.Changeset.apply_changes(changeset))

    if bill? != Product.bill?(product) and priced?(product) do
      Ecto.Changeset.add_error(
        changeset,
        :category,
        "sudah diberi harga oleh usaha, jadi tidak bisa ditukar antara tagihan dan bukan tagihan. " <>
          "Buat produk baru."
      )
    else
      changeset
    end
  end

  defp priced?(%Product{id: id}) do
    Repo.exists?(from(l in Services.Product, where: l.central_product_id == ^id),
      skip_org_id: true
    )
  end

  @doc """
  Deletes the product; fine when it was already gone. `{:error, :in_use}` once
  an organization has priced it: it can only be turned off.
  """
  def delete_product(%User{} = operator, %Product{} = product) do
    with :ok <- check_operator(operator),
         {:error, _changeset} <-
           product
           |> Ecto.Changeset.change()
           |> Ecto.Changeset.foreign_key_constraint(:id,
             name: :service_products_central_product_id_fkey
           )
           |> Repo.delete(allow_stale: true),
         do: {:error, :in_use}
  end

  @doc "The provider's public price list, as `Services.search_provider_catalog/2`; needs no account."
  def search_catalog(%User{} = operator, query) do
    with {:ok, account} <- get_account(operator),
         do:
           Services.search_provider_catalog(if(account, do: account.provider, else: "sbi"), query)
  end

  ## Prices from the provider

  @doc """
  What the provider's prices would change, saving nothing:
  `{:ok, %{rows: rows, unanswered: n}}`, a row only for a product whose cost or
  status differs (`%{product, new_cost, old_price, new_price, vendor_price, status}`;
  a bill's cost and prices stay), `unanswered` the products the provider said
  nothing about. `{:error, :no_account | :unavailable}`, the latter also when
  it answered about none.
  """
  def price_update(%User{} = operator) do
    with {:ok, products} <- list_products(operator),
         {:ok, %Account{} = account} <- get_account(operator),
         {:ok, prices} <- ask_prices(account, Enum.map(products, & &1.provider_code)) do
      {answered, unanswered} =
        Enum.split_with(products, &Map.has_key?(prices, &1.provider_code))

      rows = for product <- answered, do: price_row(product, prices[product.provider_code])
      {:ok, %{rows: Enum.filter(rows, &changed?/1), unanswered: length(unanswered)}}
    else
      {:ok, nil} -> {:error, :no_account}
      {:error, :not_platform_admin} = error -> error
      _ -> {:error, :unavailable}
    end
  end

  defp ask_prices(_account, []), do: {:ok, %{}}

  defp ask_prices(account, codes) do
    with {:ok, adapter, credentials} <- connection(account),
         true <- Code.ensure_loaded?(adapter) and function_exported?(adapter, :prices, 2),
         {:ok, prices} when prices != %{} <- adapter.prices(credentials, codes) do
      {:ok, prices}
    else
      _ -> {:error, :unavailable}
    end
  end

  defp price_row(product, info) do
    new_cost =
      if Product.bill?(product) or not price?(info.price), do: product.cost, else: info.price

    %{
      product: product,
      new_cost: new_cost,
      old_price: business_price(product),
      new_price: business_price(%{product | cost: new_cost}),
      vendor_price: info.price,
      status: info.status
    }
  end

  defp price?(price), do: price != nil and Decimal.gt?(price, 0)

  defp changed?(%{product: product} = row) do
    not Decimal.equal?(row.new_cost, product.cost) or
      row.status != (product.provider_status || "normal")
  end

  @doc """
  Saves the rows of `price_update/1`: only the cost and what the provider said,
  so a margin changed since stays; a product deleted or given another code
  since is skipped. `{:ok, count}`.
  """
  def apply_price_update(%User{} = operator, rows) do
    with :ok <- check_operator(operator) do
      now = NaiveDateTime.utc_now() |> NaiveDateTime.truncate(:second)
      Repo.transaction(fn -> rows |> Enum.map(&save_price(&1, now)) |> Enum.sum() end)
    end
  end

  defp save_price(%{product: product} = row, now) do
    cost = if Product.bill?(product), do: [], else: [cost: row.new_cost]

    {count, _} =
      Repo.update_all(
        from(p in Product,
          where: p.id == ^product.id and p.provider_code == ^product.provider_code
        ),
        set:
          cost ++
            [
              provider_price: row.vendor_price,
              provider_status: row.status,
              provider_checked_at: now,
              updated_at: now
            ]
      )

    count
  end

  ## Copying from an organization

  @doc """
  What can be copied from an organization's products:
  `{:ok, %{organization, products, without_code, already, repeated}}`. The counts
  are the products left out: without a provider code, with a code that is
  already here, and with the code of another one in `products` (the first by
  name is taken). The only place that reads another organization's products.
  """
  def copyable(%User{} = operator, organization_id) do
    with {:ok, organization} <- ServiceWallets.get_organization(operator, organization_id) do
      theirs =
        Repo.all(
          from(p in Services.Product,
            where: p.organization_id == ^organization.id and is_nil(p.deleted_at),
            where: is_nil(p.central_product_id),
            order_by: [p.name, p.id]
          ),
          skip_org_id: true
        )

      here =
        Repo.all(from p in Product, select: p.provider_code)
        |> MapSet.new(&ProductLinks.code_key/1)

      {without_code, coded} =
        Enum.split_with(theirs, &(ProductLinks.code_key(&1.provider_code) == ""))

      {already, new} = Enum.split_with(coded, &(ProductLinks.code_key(&1.provider_code) in here))
      products = Enum.uniq_by(new, &ProductLinks.code_key(&1.provider_code))

      {:ok,
       %{
         organization: organization,
         products: products,
         without_code: length(without_code),
         already: length(already),
         repeated: length(new) - length(products)
       }}
    end
  end

  @doc """
  Copies the chosen products of an organization (ids), all or none, with the
  operator's `margins`: `"margin_type"`, `"margin_value"`, `"price_rounding"` and, for
  bills, `"bill_fee"` per month. The organization's own margins aren't copied;
  its products follow the copies from now on. `{:ok, count}` or `{:error, reason}`:
  `:none_chosen`, `:changed` (one of them can't be copied any more), or the
  changeset of the product that was refused.
  """
  def copy(operator, organization_id, product_ids, margins)

  def copy(%User{} = operator, organization_id, product_ids, margins) do
    Repo.retry_transaction(fn ->
      with {:ok, %{products: products}} <- copyable(operator, organization_id),
           {:ok, chosen} <- choose(products, Enum.uniq(product_ids)),
           :ok <- insert_copies(chosen, margins) do
        length(chosen)
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp choose(_products, []), do: {:error, :none_chosen}

  defp choose(products, ids) do
    chosen = Enum.filter(products, &(&1.id in ids))
    if length(chosen) == length(ids), do: {:ok, chosen}, else: {:error, :changed}
  end

  defp insert_copies(products, margins) do
    Enum.reduce_while(products, :ok, fn product, :ok ->
      case %Product{} |> Product.changeset(copy_attrs(product, margins)) |> Repo.insert() do
        {:ok, copy} ->
          ProductLinks.link(copy)
          {:cont, :ok}

        {:error, changeset} ->
          {:halt, {:error, copy_error(changeset)}}
      end
    end)
  end

  # Another tab may have added the code since it was looked at.
  defp copy_error(%{errors: errors} = changeset),
    do: if(errors[:provider_code], do: :changed, else: changeset)

  @copied ~w(name category operator provider_code provider_check_code owner_check ask_months
             cost active)a

  defp copy_attrs(product, margins) do
    margin = if Services.Product.bill?(product), do: "bill_fee", else: "margin_value"

    product
    |> Map.take(@copied)
    |> Map.new(fn {key, value} -> {to_string(key), value} end)
    |> Map.merge(%{
      "margin_type" => margins["margin_type"],
      "margin_value" => margins[margin] || "",
      "price_rounding" => margins["price_rounding"]
    })
  end

  defp check_operator(user) do
    if Accounts.platform_admin?(user), do: :ok, else: {:error, :not_platform_admin}
  end
end
