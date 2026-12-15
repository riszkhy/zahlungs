defmodule Zahlungs.TransferAccounts do
  @moduledoc """
  The bank accounts an organization's customers transfer to (owned rows).
  Transfer is only a payment method while one of them is active
  (`Zahlungs.Organizations.payment_methods/1`). Accounts are deactivated,
  never deleted; a transfer copies its account's `label/1` as `transfer_to`.
  """

  import Ecto.Query, warn: false

  alias Zahlungs.Accounts.User
  alias Zahlungs.Repo
  alias Zahlungs.TransferAccounts.Account

  @doc "The current organization's accounts by bank and number; `active_only: true` drops inactive ones."
  def list(opts \\ []) do
    Account
    |> then(fn q -> if opts[:active_only], do: where(q, [a], a.active), else: q end)
    |> order_by([a], [a.bank_name, a.account_number])
    |> Repo.all()
  end

  @doc "One of the current organization's accounts."
  def get!(id), do: Repo.get!(Account, id)

  @doc "Whether the organization has an active account."
  def any_active?(organization_id) do
    Repo.exists?(
      from(a in Account, where: a.organization_id == ^organization_id and a.active),
      skip_org_id: true
    )
  end

  @doc "Adds an account. Admin only, by the role in the database."
  def create(%User{} = user, attrs) do
    as_admin(user, fn -> %Account{} |> Account.changeset(attrs) |> Repo.insert() end)
  end

  @doc "Changes an account's bank, number or holder. Admin only."
  def update(%User{} = user, %Account{} = account, attrs) do
    as_admin(user, fn -> account |> Account.changeset(attrs) |> Repo.update() end)
  end

  @doc "Turns an account on or off. Admin only."
  def set_active(%User{} = user, %Account{} = account, active) when is_boolean(active) do
    as_admin(user, fn -> account |> Ecto.Changeset.change(active: active) |> Repo.update() end)
  end

  @doc ~S'The text a transfer keeps: `"Bank Contoh 1234567890 a.n. Toko Contoh"`.'
  def label(%Account{} = a), do: "#{a.bank_name} #{a.account_number} a.n. #{a.account_holder}"

  @doc """
  For a transfer, locks the chosen account (`FOR UPDATE`, inside the caller's
  transaction) and gives the two columns the transaction copies:
  `{:ok, %{transfer_account_id: id, transfer_to: label}}`. No account (nil or
  blank) is `{:error, :transfer_account_required}`; an inactive one, another
  organization's or an unknown id is `{:error, :transfer_account_off}`. Any
  other method copies nothing.

  `expected` is the label the screen showed the cashier, when it knows it: an
  account changed since then is `{:error, :transfer_account_changed}`, so the
  record never names an account the customer wasn't told.
  """
  def lock_for(method, id, expected \\ nil)

  def lock_for("transfer", id, expected) do
    with {:ok, id} <- account_id(id),
         %Account{active: true} = account <-
           Repo.one(from(a in Account, where: a.id == ^id, lock: "FOR UPDATE")),
         :ok <- same_label(label(account), expected) do
      {:ok, %{transfer_account_id: account.id, transfer_to: label(account)}}
    else
      {:error, reason} -> {:error, reason}
      _ -> {:error, :transfer_account_off}
    end
  end

  def lock_for(_method, _id, _expected), do: {:ok, %{transfer_account_id: nil, transfer_to: nil}}

  defp same_label(_label, expected) when expected in [nil, ""], do: :ok
  defp same_label(label, label), do: :ok
  defp same_label(_label, _expected), do: {:error, :transfer_account_changed}

  # Ids are positive BIGINTs; anything else names no account (and a larger
  # number can't even be sent to the database).
  @max_id 9_223_372_036_854_775_807

  defp account_id(id) when is_integer(id) and id > 0 and id <= @max_id, do: {:ok, id}
  defp account_id(id) when is_integer(id), do: {:error, :transfer_account_off}

  defp account_id(id) when is_binary(id) do
    case String.trim(id) do
      "" ->
        {:error, :transfer_account_required}

      text ->
        case Integer.parse(text) do
          {id, ""} -> account_id(id)
          _ -> {:error, :transfer_account_off}
        end
    end
  end

  defp account_id(_id), do: {:error, :transfer_account_required}

  defp as_admin(user, fun) do
    Repo.put_org_id(user.organization_id)

    if Repo.exists?(from(u in User, where: u.id == ^user.id and u.role == "admin"),
         skip_org_id: true
       ),
       do: fun.(),
       else: {:error, :not_admin}
  end
end
