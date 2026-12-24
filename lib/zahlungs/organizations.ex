defmodule Zahlungs.Organizations do
  @moduledoc """
  The Organizations context: owners (tenants) of the SaaS.

  Anyone can sign a business up (`register/1`); it starts `pending` and its
  users can't log in until the platform operator approves it. The operator's
  functions here deliberately cross organizations (`skip_org_id: true`) — they
  are only reachable from the `/platform` pages, which require a platform
  admin.
  """

  import Ecto.Query, warn: false
  alias Zahlungs.Repo

  alias Zahlungs.Accounts
  alias Zahlungs.Accounts.User
  alias Zahlungs.CentralServices.ProviderBalance
  alias Zahlungs.Organizations.{Organization, Signup}
  alias Zahlungs.Stores
  alias Zahlungs.Stores.Store

  @doc """
  Stamps a new row of an owned table with the current organization (see
  `Zahlungs.Repo`). Rows that already belong to one keep it.
  """
  def put_organization(%Ecto.Changeset{} = changeset) do
    if Ecto.Changeset.get_field(changeset, :organization_id),
      do: changeset,
      else: Ecto.Changeset.put_change(changeset, :organization_id, Repo.get_org_id())
  end

  ## Sign-up

  @doc "A changeset for the public sign-up form."
  def change_signup(attrs \\ %{}), do: Signup.changeset(%Signup{}, attrs)

  @doc """
  Registers a business: the organization (pending approval), its first store
  ("Toko Utama") and the owner's account (an admin of that organization) — all
  or nothing.

  Returns `{:ok, %{organization: org, store: store, owner: user}}` or
  `{:error, changeset}` with the sign-up form's changeset.
  """
  def register(attrs) do
    changeset = Signup.changeset(%Signup{}, attrs)

    with {:ok, signup} <- Ecto.Changeset.apply_action(changeset, :insert) do
      # The new organization's rows are written as that organization, without
      # leaving it as the caller's current one.
      previous = Repo.get_org_id()

      result =
        try do
          Repo.transaction(fn -> insert_all(signup, changeset) end)
        after
          Repo.put_org_id(previous)
        end

      # After the commit, so a listener that reloads finds the new rows.
      announce(result, & &1.organization)
    end
  end

  defp insert_all(signup, changeset) do
    organization =
      %Organization{}
      |> Organization.registration_changeset(%{
        name: signup.business_name,
        phone: signup.phone,
        business_type: signup.business_type
      })
      |> Repo.insert!()

    Repo.put_org_id(organization.id)

    {:ok, store} = Stores.create_store(first_store(signup.business_type))

    case Accounts.create_user(%{
           "name" => signup.name,
           "email" => signup.email,
           "password" => signup.password,
           "role" => "admin",
           "store_id" => store.id
         }) do
      {:ok, owner} ->
        %{organization: organization, store: store, owner: owner}

      {:error, user_changeset} ->
        Repo.rollback(Signup.copy_errors(changeset, user_changeset))
    end
  end

  # The first store follows the organization's type (business_type nil).
  defp first_store("coffee"), do: %{name: "Kedai Utama", code: "KU"}
  defp first_store(_retail), do: %{name: "Toko Utama", code: "TU"}

  ## Business type

  @doc "The organization's business type: `\"retail\"` or `\"coffee\"`."
  def business_type(organization_id) do
    Repo.one(from o in Organization, where: o.id == ^organization_id, select: o.business_type) ||
      "retail"
  end

  @doc """
  Sets the organization's business type, the one its stores without their own
  follow. Admin only, by the role in the database. Refused with `:open_shift`
  while any store that follows it has an open shift, so a cashier screen never
  changes under a cashier; the organization row is locked while checking.

  Returns `{:ok, organization}`, `{:error, :not_admin}`, `{:error, :open_shift}`
  or `{:error, changeset}`.
  """
  def set_business_type(%User{} = user, type) do
    Repo.put_org_id(user.organization_id)

    Repo.transaction(fn ->
      organization =
        Repo.one!(
          from o in Organization, where: o.id == ^user.organization_id, lock: "FOR UPDATE"
        )

      cond do
        not admin_in_db?(user) ->
          Repo.rollback(:not_admin)

        following_store_open?(organization.id) ->
          Repo.rollback(:open_shift)

        true ->
          update_business_type(organization, type)
      end
    end)
  end

  defp update_business_type(organization, type) do
    organization
    |> Organization.business_type_changeset(%{business_type: type})
    |> Repo.update()
    |> case do
      {:ok, organization} -> organization
      {:error, changeset} -> Repo.rollback(changeset)
    end
  end

  ## Payment methods

  @payment_methods [
    {"cash", "Tunai"},
    {"qris", "QRIS"},
    {"card", "Kartu"},
    {"transfer", "Transfer"},
    {"credit", "Piutang"}
  ]

  # The column that turns each method on; cash has none, it is always on.
  @method_fields %{
    "qris" => :accepts_qris,
    "card" => :accepts_card,
    "transfer" => :accepts_transfer,
    "credit" => :accepts_credit
  }

  @doc "Every payment method there is, as `{value, label}`, in the order they are shown."
  def all_payment_methods, do: @payment_methods

  @doc """
  The payment methods the organization takes, cash first. `"credit"` (Piutang)
  is for goods sales only. Transfer counts only while the organization has an
  active transfer account (`Zahlungs.TransferAccounts`).
  """
  def payment_methods(organization_id) do
    methods = chosen_payment_methods(organization_id)

    if "transfer" in methods and not Zahlungs.TransferAccounts.any_active?(organization_id),
      do: methods -- ["transfer"],
      else: methods
  end

  @doc """
  The methods the admin has ticked, cash first, whether or not they can be
  used yet (Transfer without an active account): what the settings page shows.
  """
  def chosen_payment_methods(organization_id) do
    organization = Repo.get!(Organization, organization_id)

    for {method, _label} <- @payment_methods, takes?(organization, method), do: method
  end

  defp takes?(_organization, "cash"), do: true
  defp takes?(organization, method), do: Map.fetch!(organization, @method_fields[method])

  @doc """
  The methods that settle an amount in full: for services and repayments,
  which are never themselves on credit.
  """
  def paid_methods(organization_id), do: payment_methods(organization_id) -- ["credit"]

  @doc """
  `:ok` when `method` is one of `methods`, else `{:error, :payment_method_off}`,
  for a name that isn't a method too. No method (nil or blank) is cash.
  """
  def check_payment_method(method, _methods) when method in [nil, "", "cash"], do: :ok

  def check_payment_method(method, methods),
    do: if(method in methods, do: :ok, else: {:error, :payment_method_off})

  @doc """
  Sets the payment methods the organization takes: those in the list are on,
  the rest off. Cash stays on whatever the list says, and a name that isn't a
  method is ignored. Admin only, by the role in the database. Records made
  with a method turned off later stay as they are.
  """
  def set_payment_methods(%User{} = user, methods) when is_list(methods) do
    Repo.put_org_id(user.organization_id)

    if admin_in_db?(user) do
      Organization
      |> Repo.get!(user.organization_id)
      |> Ecto.Changeset.change(
        for {method, field} <- @method_fields, do: {field, method in methods}
      )
      |> Repo.update()
    else
      {:error, :not_admin}
    end
  end

  defp admin_in_db?(user),
    do: Repo.exists?(from u in User, where: u.id == ^user.id and u.role == "admin")

  defp following_store_open?(organization_id) do
    Repo.exists?(
      from s in Zahlungs.Shifts.Shift,
        join: st in Store,
        on: st.id == s.store_id,
        where:
          st.organization_id == ^organization_id and is_nil(st.business_type) and
            s.status == "open"
    )
  end

  ## Announcing changes

  @topic "organizations"

  @doc """
  Subscribes the calling process to `{:organizations_changed, organization_id}`,
  sent when a business signs up or an organization's status changes. The
  platform operator's page uses it to show new sign-ups as they arrive.
  """
  def subscribe, do: Phoenix.PubSub.subscribe(Zahlungs.PubSub, @topic)

  defp announce({:ok, result}, organization) do
    message = {:organizations_changed, organization.(result).id}
    Phoenix.PubSub.broadcast(Zahlungs.PubSub, @topic, message)
    {:ok, result}
  end

  defp announce(error, _organization), do: error

  ## Reading

  def get_organization!(id), do: Repo.get!(Organization, id)

  @doc "Gets an organization, or nil (also for a nil id)."
  def get_organization(nil), do: nil
  def get_organization(id), do: Repo.get(Organization, id)

  @doc """
  Lists organizations for the platform operator, newest first, each as
  `%{organization: org, owner_email: email | nil, stores: n, users: n}`.

  Options: `:status` to filter.
  """
  def list_organizations(opts \\ []) do
    organizations =
      Organization
      |> filter_status(opts[:status])
      |> order_by(desc: :inserted_at, desc: :id)
      |> Repo.all()

    ids = Enum.map(organizations, & &1.id)

    owners =
      Repo.all(
        from(u in User,
          where: u.organization_id in ^ids and u.role == "admin",
          group_by: u.organization_id,
          select: {u.organization_id, min(u.email), count(u.id)}
        ),
        skip_org_id: true
      )
      |> Map.new(fn {id, email, _admins} -> {id, email} end)

    users = count_by_org(User, ids)
    stores = count_by_org(Store, ids)

    Enum.map(organizations, fn organization ->
      %{
        organization: organization,
        owner_email: owners[organization.id],
        users: Map.get(users, organization.id, 0),
        stores: Map.get(stores, organization.id, 0)
      }
    end)
  end

  @doc """
  How many organizations are in each status, as `%{status => count}` with
  every status present. `counts["pending"]` is what waits for the operator.
  """
  def count_by_status do
    counts =
      Map.new(
        Repo.all(from o in Organization, group_by: o.status, select: {o.status, count(o.id)})
      )

    Map.new(Organization.statuses(), &{&1, Map.get(counts, &1, 0)})
  end

  defp filter_status(query, status) when status in [nil, ""], do: query
  defp filter_status(query, status), do: where(query, [o], o.status == ^status)

  defp count_by_org(schema, ids) do
    Repo.all(
      from(r in schema,
        where: r.organization_id in ^ids,
        group_by: r.organization_id,
        select: {r.organization_id, count(r.id)}
      ),
      skip_org_id: true
    )
    |> Map.new()
  end

  ## Review (platform operator)

  # pending -> active | rejected; active <-> suspended; a rejection can be undone.
  @transitions %{
    "pending" => ~w(active rejected),
    "active" => ~w(suspended),
    "suspended" => ~w(active),
    "rejected" => ~w(active)
  }

  @doc """
  Changes an organization's status, recording who did it and an optional note.
  Returns `{:error, :invalid_transition}` for a change that makes no sense
  (e.g. suspending a pending organization).
  """
  def set_status(%Organization{} = organization, status, %User{} = reviewer, note \\ nil) do
    if status in Map.get(@transitions, organization.status, []) do
      organization
      |> Organization.review_changeset(status, reviewer.id, note)
      |> Repo.update()
      |> announce(& &1)
      |> tap(fn
        # Whether anybody sells central services may have changed with it.
        {:ok, _organization} -> ProviderBalance.announce()
        _error -> :ok
      end)
    else
      {:error, :invalid_transition}
    end
  end

  @doc "Records the manually agreed billing: paid-until date and a note."
  def update_billing(%Organization{} = organization, attrs) do
    organization
    |> Organization.billing_changeset(attrs)
    |> Repo.update()
  end

  def change_billing(%Organization{} = organization, attrs \\ %{}) do
    Organization.billing_changeset(organization, attrs)
  end
end
