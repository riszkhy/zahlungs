defmodule Zahlungs.TopupRequests do
  @moduledoc """
  Requests to add to an organization's service balance (spec
  `docs/superpowers/specs/2026-12-23-pengajuan-saldo-design.md`). An admin
  transfers to one of the operator's accounts (`Zahlungs.TopupAccounts`) and sends
  the proof; the platform operator approves or rejects.

  The balance itself is written only by `Zahlungs.ServiceWallets`, in the
  transaction that approves, so a request adds its money once however many
  times it is approved. Every role and organization here is read from the
  database.
  """
  import Ecto.Query

  alias Zahlungs.{Accounts, Repo, ServiceWallets, TopupAccounts}
  alias Zahlungs.Accounts.User
  alias Zahlungs.Organizations.Organization
  alias Zahlungs.TopupRequests.{Proofs, Request}

  @max_pending 3
  @max_id 9_223_372_036_854_775_807

  @doc "How many requests of one organization may wait at a time."
  def max_pending, do: @max_pending

  ## Reading

  @doc """
  An organization's requests, newest first, each with its `entry`. Checks no
  role: the caller gives an organization it may read. Options: `:limit`
  (default 25) and `:offset`.
  """
  def list_for(organization_id, opts \\ []) do
    Repo.all(
      from(r in Request,
        where: r.organization_id == ^organization_id,
        left_join: e in assoc(r, :entry),
        preload: [entry: e],
        order_by: [desc: r.id],
        limit: ^Keyword.get(opts, :limit, 25),
        offset: ^Keyword.get(opts, :offset, 0)
      ),
      skip_org_id: true
    )
  end

  @doc "Whether the organization has as many requests waiting as it may."
  def full?(organization_id), do: count_pending(organization_id) >= @max_pending

  @doc "Whether a request of the organization is waiting for the operator."
  def pending?(organization_id), do: count_pending(organization_id) > 0

  defp count_pending(organization_id) do
    Repo.aggregate(
      from(r in Request, where: r.organization_id == ^organization_id and r.status == "pending"),
      :count,
      skip_org_id: true
    )
  end

  @doc "How many requests the organization has made."
  def count_for(organization_id) do
    Repo.aggregate(
      from(r in Request, where: r.organization_id == ^organization_id),
      :count,
      skip_org_id: true
    )
  end

  @doc """
  For the platform operator: `{:ok, requests}`, every waiting one, oldest
  first, with its `organization` and `requested_by`.
  """
  def list_pending(%User{} = operator) do
    with :ok <- check_operator(operator) do
      query = from r in with_people(), where: r.status == "pending", order_by: r.id
      {:ok, Repo.all(query, skip_org_id: true)}
    end
  end

  @doc "One request for the platform operator, as in `list_pending/1`, whatever its status."
  def get_request(%User{} = operator, id) do
    with :ok <- check_operator(operator),
         {:ok, id} <- parse_id(id),
         %Request{} = request <-
           Repo.one(from(r in with_people(), where: r.id == ^id), skip_org_id: true) do
      {:ok, request}
    else
      nil -> {:error, :not_found}
      error -> error
    end
  end

  defp with_people do
    from r in Request,
      join: o in assoc(r, :organization),
      left_join: u in assoc(r, :requested_by),
      preload: [organization: o, requested_by: u]
  end

  @doc """
  The proof's file, `{:ok, path, content_type}`, for the platform operator or
  an admin of the request's own organization; `{:error, :not_found}` for
  anyone else, and when the file is gone; `{:error, :storage}` when S3 has it
  but doesn't answer.
  """
  def proof(%User{} = user, id) do
    with {:ok, id} <- parse_id(id),
         {:ok, readable} <- readable_by(user),
         %Request{} = request <-
           Repo.one(from(r in readable, where: r.id == ^id), skip_org_id: true),
         {:ok, path} <- Proofs.fetch(request.organization_id, request.proof) do
      {:ok, path, Proofs.content_type(request.proof)}
    else
      {:error, :storage} -> {:error, :storage}
      _ -> {:error, :not_found}
    end
  end

  defp readable_by(user) do
    if Accounts.platform_admin?(user) do
      {:ok, Request}
    else
      with {:ok, organization_id} <- admin_organization(user),
           do: {:ok, from(r in Request, where: r.organization_id == ^organization_id)}
    end
  end

  ## The admin's side

  @doc "The checked changeset of a request's `\"amount\"` and `\"note\"`."
  def change_request(attrs), do: Request.changeset(attrs)

  @doc """
  Asks for a top-up of the admin's own organization: `"amount"` (whole
  rupiah), an optional `"note"`, and the proof's bytes. Returns `{:ok,
  request}` or `{:error, reason}`: `:not_admin`, `:no_account` (none is active),
  a changeset, `:account_required`,
  `:proof_required`, `:invalid_image`, `:too_large`, `:not_active`,
  `:too_many` (#{@max_pending} already waiting) or `:storage` (the proof couldn't
  be stored). A refusal leaves no file.

  `account` is the operator's account the admin transferred to, as the popup
  showed it: the request names it as it was, even when it was changed or turned
  off since, because the money went there.
  """
  def submit(%User{} = admin, attrs, proof, account) do
    with {:ok, organization_id} <- admin_organization(admin),
         :ok <- check_open(),
         {:ok, _request} <- attrs |> Request.changeset() |> Ecto.Changeset.apply_action(:insert),
         {:ok, transfer_to} <- transfer_to(account),
         {:ok, name} <- Proofs.name_for(proof),
         :ok <- check_full(organization_id),
         :ok <- Proofs.store(organization_id, name, proof) do
      changeset =
        attrs
        |> Request.changeset()
        |> Ecto.Changeset.change(
          organization_id: organization_id,
          requested_by_id: admin.id,
          transfer_to: transfer_to,
          proof: name
        )

      announce(insert_with_proof(organization_id, changeset, name))
    end
  end

  defp check_open, do: if(TopupAccounts.any_active?(), do: :ok, else: {:error, :no_account})

  defp transfer_to(nil), do: {:error, :account_required}
  defp transfer_to(account), do: {:ok, TopupAccounts.label(account)}

  # Only saves an upload that would be for nothing; check_room/1 decides.
  defp check_full(organization_id),
    do: if(full?(organization_id), do: {:error, :too_many}, else: :ok)

  # The proof is stored already, so the organization's row isn't locked while it
  # is sent; without its request it goes again.
  defp insert_with_proof(organization_id, changeset, name) do
    result =
      Repo.transaction(fn ->
        check_room(organization_id)
        Repo.insert!(changeset)
      end)

    if match?({:error, _reason}, result), do: Proofs.discard(organization_id, name)
    result
  rescue
    error ->
      Proofs.discard(organization_id, name)
      reraise error, __STACKTRACE__
  end

  # The organization's row is locked, so two requests at once are counted one
  # after the other.
  defp check_room(organization_id) do
    organization =
      Repo.one!(from o in Organization, where: o.id == ^organization_id, lock: "FOR UPDATE")

    if organization.status != "active", do: Repo.rollback(:not_active)
    if full?(organization_id), do: Repo.rollback(:too_many)
  end

  @doc """
  Takes back a waiting request of the admin's own organization. Errors:
  `:not_admin`, `:not_found`, `:not_pending`.
  """
  def cancel(%User{} = admin, id) do
    with {:ok, organization_id} <- admin_organization(admin),
         {:ok, id} <- parse_id(id) do
      from(r in Request, where: r.id == ^id and r.organization_id == ^organization_id)
      |> decide(&(&1 |> Request.decision_changeset("cancelled", admin.id, nil) |> save()))
    end
  end

  ## The operator's side

  @doc """
  Approves a waiting request and adds `amount`, what really came in, to the
  balance. When it isn't the amount asked for, `reason` is required. Errors:
  `:not_platform_admin`, `:not_found`, `:not_pending`, `:not_active`,
  `:reason_required` or a changeset.
  """
  def approve(%User{} = operator, id, amount, reason) do
    with :ok <- check_operator(operator),
         {:ok, id} <- parse_id(id),
         {:ok, %{amount: amount}} <-
           "topup"
           |> ServiceWallets.change_entry(%{"amount" => amount})
           |> Ecto.Changeset.apply_action(:insert) do
      result = decide(by_id(id), &approve_locked(&1, operator, amount, reason))

      with {:ok, request} <- result do
        ServiceWallets.announce_change(request.organization_id)
        {:ok, request}
      end
    end
  end

  defp approve_locked(request, operator, amount, reason) do
    if blank?(reason) and not Decimal.equal?(amount, request.amount),
      do: Repo.rollback(:reason_required)

    approved = Request.decision_changeset(request, "approved", operator.id, reason)
    valid!(approved)
    note = entry_note(request, Ecto.Changeset.get_field(approved, :decision_note))

    entry =
      ServiceWallets.add_topup(operator, request.organization_id, %{
        "amount" => amount,
        "note" => note
      })

    approved |> Ecto.Changeset.change(entry_id: entry.id) |> save()
  end

  defp entry_note(request, nil), do: "Pengajuan ##{request.id}"
  defp entry_note(request, reason), do: "Pengajuan ##{request.id}: #{reason}"

  @doc "Rejects a waiting request; the reason is required. Errors as `approve/4`."
  def reject(%User{} = operator, id, reason) do
    with :ok <- check_operator(operator),
         {:ok, id} <- parse_id(id) do
      decide(by_id(id), &reject_locked(&1, operator, reason))
    end
  end

  defp reject_locked(request, operator, reason) do
    if blank?(reason), do: Repo.rollback(:reason_required)
    request |> Request.decision_changeset("rejected", operator.id, reason) |> save()
  end

  defp by_id(id), do: from(r in Request, where: r.id == ^id)

  # Runs `fun` on the locked request, if it is still waiting.
  defp decide(query, fun) do
    fn ->
      case Repo.one(from(r in query, lock: "FOR UPDATE"), skip_org_id: true) do
        nil -> Repo.rollback(:not_found)
        %Request{status: "pending"} = request -> fun.(request)
        %Request{} -> Repo.rollback(:not_pending)
      end
    end
    |> Repo.retry_transaction()
    |> announce()
  end

  defp save(changeset) do
    valid!(changeset)
    Repo.update!(changeset)
  end

  defp valid!(%{valid?: true}), do: :ok
  defp valid!(changeset), do: Repo.rollback(%{changeset | action: :update})

  defp blank?(text), do: String.trim(text || "") == ""

  ## Who is asking

  defp check_operator(user) do
    if Accounts.platform_admin?(user), do: :ok, else: {:error, :not_platform_admin}
  end

  defp admin_organization(%User{id: id}) do
    query = from u in User, where: u.id == ^id and u.role == "admin", select: u.organization_id

    case Repo.one(query, skip_org_id: true) do
      nil -> {:error, :not_admin}
      organization_id -> {:ok, organization_id}
    end
  end

  defp parse_id(id) when is_integer(id) and id > 0 and id <= @max_id, do: {:ok, id}

  defp parse_id(id) when is_binary(id) do
    case Integer.parse(id) do
      {n, ""} -> parse_id(n)
      _ -> {:error, :not_found}
    end
  end

  defp parse_id(_id), do: {:error, :not_found}

  ## Announcing changes

  @topic "topup_requests"

  @doc """
  Subscribes the calling process to `{:topup_requests_changed,
  organization_id}`: those of one organization, or `:all` for the operator.
  """
  def subscribe(:all), do: Phoenix.PubSub.subscribe(Zahlungs.PubSub, @topic)

  def subscribe(organization_id),
    do: Phoenix.PubSub.subscribe(Zahlungs.PubSub, "#{@topic}:#{organization_id}")

  defp announce({:ok, request}) do
    id = request.organization_id

    for topic <- [@topic, "#{@topic}:#{id}"],
        do: Phoenix.PubSub.broadcast(Zahlungs.PubSub, topic, {:topup_requests_changed, id})

    {:ok, request}
  end

  defp announce(error), do: error
end
