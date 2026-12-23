defmodule Zahlungs.Services.Settling do
  @moduledoc """
  What a person's decision changes on a service: a review of a contradicting
  answer, a correction of a final status, or a mark by hand. One set of rules
  for an organization's admin (`Zahlungs.Services`) and the platform operator
  (`Zahlungs.Services.CentralDesk`).

  Who may decide is the caller's to check, and so is the row: it must be
  locked. Each function returns `{:ok, changeset}` for the caller to save, or
  `{:error, reason}`.
  """
  import Ecto.Query, only: [from: 2]

  alias Ecto.Changeset
  alias Zahlungs.Repo
  alias Zahlungs.Services.Transaction
  alias Zahlungs.Shifts.Shift

  @reason_max 200
  @token_sn_max 64

  @doc """
  A decision on a service in review: `:keep` its status, `:refund` a success
  (its money then waits to go back), or make an unrefunded failure a
  `:success`. Anything else is `{:error, :not_in_review}`.
  """
  def review(%Transaction{review_reason: reason} = transaction, user, :keep)
      when is_binary(reason),
      do: {:ok, reviewed(transaction, user)}

  def review(%Transaction{status: "success", review_reason: reason} = transaction, user, :refund)
      when is_binary(reason) do
    {:ok, transaction |> reviewed(user) |> Changeset.change(failed(transaction, reason))}
  end

  def review(
        %Transaction{status: "failed", refunded_at: nil, review_reason: reason} = transaction,
        user,
        :success
      )
      when is_binary(reason),
      do: {:ok, transaction |> reviewed(user) |> Changeset.change(succeeded())}

  def review(_transaction, _user, _decision), do: {:error, :not_in_review}

  defp reviewed(transaction, user) do
    Changeset.change(transaction,
      review_reason: nil,
      reviewed_at: now(),
      reviewed_by_id: user.id
    )
  end

  @doc """
  A final status turned round, with who, when and why. `token_sn` fills the SN
  of a success. `{:error, :in_review | :not_final | :same_status | :refunded}`.
  """
  def correct(%Transaction{review_reason: review}, _user, _to, _reason, _sn)
      when is_binary(review),
      do: {:error, :in_review}

  def correct(%Transaction{status: "processing"}, _user, _to, _reason, _sn),
    do: {:error, :not_final}

  def correct(%Transaction{status: to}, _user, to, _reason, _sn), do: {:error, :same_status}

  def correct(%Transaction{status: "success"} = transaction, user, "failed", reason, _sn),
    do: {:ok, corrected(transaction, user, reason, failed(transaction, reason))}

  def correct(%Transaction{status: "failed"} = transaction, user, "success", reason, sn) do
    if Transaction.awaiting_refund?(transaction) do
      changes = if sn, do: [{:token_sn, sn} | succeeded()], else: succeeded()
      {:ok, corrected(transaction, user, reason, changes)}
    else
      {:error, :refunded}
    end
  end

  defp corrected(transaction, user, reason, changes) do
    transaction
    |> Changeset.change(changes)
    |> Changeset.change(
      corrected_at: now(),
      corrected_by_id: user.id,
      correction_reason: reason
    )
  end

  @doc "A processing service the provider left waiting, settled by hand."
  def mark(%Transaction{status: "processing"} = transaction, user, {:success, token_sn}),
    do: {:ok, marked(transaction, user, [{:token_sn, token_sn} | succeeded()])}

  def mark(%Transaction{status: "processing"} = transaction, user, {:failed, reason}),
    do: {:ok, marked(transaction, user, failed(transaction, reason))}

  def mark(_transaction, _user, _result), do: {:error, :not_processing}

  defp marked(transaction, user, changes),
    do: Changeset.change(transaction, [{:resolved_by_id, user.id} | changes])

  # A failure's money waits to go back (see `Transaction.awaiting_refund?/1`);
  # on a closed shift it keeps counting there and is refunded from another.
  defp failed(transaction, reason) do
    [
      status: "failed",
      failure_reason: reason,
      resolved_at: now(),
      failed_after_shift_close: shift_closed?(transaction)
    ]
  end

  defp succeeded do
    [
      status: "success",
      failure_reason: nil,
      provider_message: nil,
      failed_after_shift_close: false,
      resolved_at: now()
    ]
  end

  @doc "Whether the shift a service was recorded on is closed."
  def shift_closed?(%Transaction{shift_id: shift_id}),
    do: Repo.exists?(from s in Shift, where: s.id == ^shift_id and s.status == "closed")

  @doc "How long a reason may be, in characters."
  def reason_max, do: @reason_max

  @doc "A typed reason, trimmed: `{:ok, text}` or `{:error, :reason_required}`."
  def reason(text) when is_binary(text) do
    text = String.trim(text)

    if text != "" and String.length(text) <= @reason_max,
      do: {:ok, text},
      else: {:error, :reason_required}
  end

  def reason(_text), do: {:error, :reason_required}

  @doc "A typed SN, trimmed: `{:ok, text | nil}` or `{:error, :invalid_token_sn}`."
  def token_sn(text) when is_binary(text) do
    text = String.trim(text)

    cond do
      text == "" -> {:ok, nil}
      String.length(text) <= @token_sn_max -> {:ok, text}
      true -> {:error, :invalid_token_sn}
    end
  end

  def token_sn(_text), do: {:ok, nil}

  defp now, do: NaiveDateTime.truncate(NaiveDateTime.utc_now(), :second)
end
