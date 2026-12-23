defmodule Zahlungs.CentralServices do
  @moduledoc """
  Central services, stage 2 (spec
  `docs/superpowers/specs/2026-12-23-layanan-pusat-design.md`): the platform
  operator's one account at the provider, and one list of products with the
  price an organization will pay ("harga usaha"). **No service sale uses it yet**:
  organizations sell through their own deposit accounts.

  Every function takes the acting user and refuses anyone but the platform
  operator, by the role in the database (`{:error, :not_platform_admin}`).
  """

  import Ecto.Query, warn: false

  alias Zahlungs.{Accounts, Deposits, Repo, Services}
  alias Zahlungs.Accounts.User
  alias Zahlungs.CentralServices.{Account, Product}
  alias Zahlungs.Deposits.Credentials
  alias Zahlungs.Services.{Pricing, Provider}

  ## The account

  @doc "The account, `{:ok, account | nil}`."
  def get_account(%User{} = operator) do
    with :ok <- check_operator(operator), do: {:ok, Repo.get(Account, 1)}
  end

  @doc """
  Saves the account: `"provider"` and `"credentials"` (a map; a blank one keeps
  what is stored for that provider). `{:ok, account}` or `{:error, changeset}`.
  """
  def save_account(%User{} = operator, attrs) do
    with {:ok, stored} <- get_account(operator) do
      stored
      |> Account.changeset(attrs)
      |> Repo.insert(
        on_conflict: {:replace, [:provider, :credentials, :updated_at]},
        conflict_target: []
      )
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

  @doc "The stored credentials that aren't secret (SBI: the member ID)."
  def public_values(%Account{} = account) do
    public = for {key, _label, :text} <- Deposits.credential_fields(account.provider), do: key

    case connection(account) do
      {:ok, _adapter, credentials} -> Map.take(credentials, public)
      {:error, :credentials} -> %{}
    end
  end

  @doc """
  Asks the provider whether the account works: `{:ok, balance}` (nil when it
  has none to tell), or `{:error, reason}`, `:no_account` or a message.
  """
  def check(%User{} = operator) do
    with {:ok, %Account{} = account} <- get_account(operator),
         {:ok, adapter, credentials} <- connection(account) do
      ask_balance(adapter, credentials)
    else
      {:ok, nil} -> {:error, :no_account}
      {:error, :credentials} -> {:error, "Kredensial tidak bisa dibaca. Isi ulang kredensialnya."}
      error -> error
    end
  end

  defp ask_balance(adapter, credentials) do
    if Code.ensure_loaded?(adapter) and function_exported?(adapter, :balance, 1),
      do: adapter.balance(credentials),
      else: with(:ok <- adapter.ping(credentials), do: {:ok, nil})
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

  def create_product(%User{} = operator, attrs) do
    with :ok <- check_operator(operator),
         do: %Product{} |> Product.changeset(attrs) |> Repo.insert()
  end

  def update_product(%User{} = operator, %Product{} = product, attrs) do
    with :ok <- check_operator(operator) do
      product
      |> Product.changeset(attrs)
      |> Repo.update(stale_error_field: :name, stale_error_message: "produk ini sudah dihapus")
    end
  end

  @doc "Deletes the product; fine when it was already gone."
  def delete_product(%User{} = operator, %Product{} = product) do
    with :ok <- check_operator(operator), do: Repo.delete(product, allow_stale: true)
  end

  @doc "The provider's public price list, as `Services.search_provider_catalog/2`; needs no account."
  def search_catalog(%User{} = operator, query) do
    with {:ok, account} <- get_account(operator),
         do:
           Services.search_provider_catalog(if(account, do: account.provider, else: "sbi"), query)
  end

  defp check_operator(user) do
    if Accounts.platform_admin?(user), do: :ok, else: {:error, :not_platform_admin}
  end
end
