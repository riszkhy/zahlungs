defmodule Zahlungs.Stores do
  @moduledoc """
  The Stores context: the shop's branches.

  The catalog (products, categories, suppliers) and users are shared by all
  stores; stock, shifts and sales belong to one. Stores are never deleted, only
  deactivated, because sales and shifts keep pointing at them.
  """

  import Ecto.Query, warn: false
  alias Zahlungs.Repo

  alias Zahlungs.Stores.Store

  @doc "Lists all stores (active or not), ordered by name."
  def list_stores do
    Repo.all(from s in Store, order_by: s.name)
  end

  @doc "Lists the active stores, ordered by name."
  def list_active_stores do
    Repo.all(from s in Store, where: s.active == true, order_by: s.name)
  end

  @doc "Returns `{name, id}` tuples of the active stores, for select inputs."
  def store_options do
    Enum.map(list_active_stores(), &{&1.name, &1.id})
  end

  def get_store!(id), do: Repo.get!(Store, id)

  @doc "The ids of every store of the current organization, active or not."
  def store_ids, do: Repo.all(from s in Store, select: s.id)

  @doc "Gets an active store by id, or nil (also for a nil or unknown id)."
  def get_active_store(nil), do: nil

  def get_active_store(id) do
    Repo.one(from s in Store, where: s.id == ^id and s.active == true)
  end

  @doc "The store used when none was chosen: the oldest active one, or nil."
  def default_store do
    Repo.one(from s in Store, where: s.active == true, order_by: s.id, limit: 1)
  end

  def create_store(attrs \\ %{}) do
    %Store{}
    |> Store.changeset(attrs)
    |> Repo.insert()
  end

  @doc """
  Registers a new branch: the store and, unless `cashier_attrs` is `nil`, its
  first cashier account — both or neither.

  The cashier is created from `name`, `email` and `password` only (string or
  atom keys). Its role is always `"cashier"` and its store always the new one,
  whatever the caller passes. `nil` means "no cashier"; any map, even an empty
  one, is an attempt to create one and fails validation if incomplete.

  Returns `{:ok, %{store: store, cashier: user_or_nil}}`,
  `{:error, :store, changeset}` or `{:error, :cashier, changeset}`.
  """
  def register_branch(store_attrs, cashier_attrs \\ nil) do
    Ecto.Multi.new()
    |> Ecto.Multi.insert(:store, Store.changeset(%Store{}, store_attrs))
    |> Ecto.Multi.run(:cashier, fn _repo, %{store: store} ->
      create_first_cashier(store, cashier_attrs)
    end)
    |> Repo.transaction()
    |> case do
      {:ok, %{store: store, cashier: cashier}} -> {:ok, %{store: store, cashier: cashier}}
      {:error, step, changeset, _changes} -> {:error, step, changeset}
    end
  end

  defp create_first_cashier(_store, nil), do: {:ok, nil}

  defp create_first_cashier(store, attrs) do
    Zahlungs.Accounts.create_user(%{
      "name" => attrs["name"] || attrs[:name],
      "email" => attrs["email"] || attrs[:email],
      "password" => attrs["password"] || attrs[:password],
      "role" => "cashier",
      "store_id" => store.id
    })
  end

  @business_types [{"Toko", "retail"}, {"Kedai kopi", "coffee"}]

  @doc "The business types, as `{label, value}` for a select."
  def business_types, do: @business_types

  @doc """
  The store's effective business type: its own, or its organization's when
  it has none (`nil` = follow the organization).
  """
  def business_type(%Store{business_type: type}) when type in ["retail", "coffee"], do: type

  def business_type(%Store{organization_id: org_id}) do
    Repo.one(
      from o in Zahlungs.Organizations.Organization,
        where: o.id == ^org_id,
        select: o.business_type
    ) || "retail"
  end

  @doc """
  Does the current organization sell as a coffee shop anywhere: itself, or in
  one of its active stores?
  """
  def any_coffee? do
    Zahlungs.Organizations.business_type(Repo.org_id!()) == "coffee" or
      Repo.exists?(from s in Store, where: s.active and s.business_type == "coffee")
  end

  @open_shift_message "Tidak bisa diubah selama ada shift yang masih buka di cabang ini."

  @doc """
  Updates a store. Its effective business type can't change while it has an
  open shift (the cashier screen would change under the cashier): the row is
  locked and the shift checked in the database, whatever the struct says.
  """
  def update_store(%Store{} = store, attrs) do
    Repo.transaction(fn ->
      locked = Repo.one!(from s in Store, where: s.id == ^store.id, lock: "FOR UPDATE")
      changeset = Store.changeset(locked, attrs)

      changeset
      |> check_type_change(locked)
      |> Repo.update()
      |> case do
        {:ok, store} -> store
        {:error, changeset} -> Repo.rollback(changeset)
      end
    end)
  end

  defp check_type_change(changeset, locked) do
    new_type =
      business_type(%{
        locked
        | business_type: Ecto.Changeset.get_field(changeset, :business_type)
      })

    if changeset.valid? and new_type != business_type(locked) and open_shift?(locked.id),
      do: Ecto.Changeset.add_error(changeset, :business_type, @open_shift_message),
      else: changeset
  end

  defp open_shift?(store_id) do
    Repo.exists?(
      from s in Zahlungs.Shifts.Shift, where: s.store_id == ^store_id and s.status == "open"
    )
  end

  @doc "Activates/deactivates a store. Cashiers of an inactive store can't log in."
  def set_store_active(%Store{} = store, active) when is_boolean(active) do
    store
    |> Ecto.Changeset.change(active: active)
    |> Repo.update()
  end

  def change_store(%Store{} = store, attrs \\ %{}) do
    Store.changeset(store, attrs)
  end
end
