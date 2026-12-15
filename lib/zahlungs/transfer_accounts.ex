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

  defp as_admin(user, fun) do
    Repo.put_org_id(user.organization_id)

    if Repo.exists?(from(u in User, where: u.id == ^user.id and u.role == "admin"),
         skip_org_id: true
       ),
       do: fun.(),
       else: {:error, :not_admin}
  end
end
