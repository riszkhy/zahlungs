defmodule Zahlungs.TopupRequests.Proofs do
  @moduledoc """
  Transfer proofs, kept by `Zahlungs.Uploads` (on the server's disk or in an S3
  bucket) as `topup_proofs/<organization_id>/<32 hex>.<ext>`. They show people's
  names and account numbers, so unlike product photos they have no
  public address: only `ZahlungsWeb.TopupProofController` hands them out. They
  are financial records and are never deleted.
  """

  alias Zahlungs.{Images, Uploads}

  @max_bytes 2_000_000

  @doc "The most bytes one proof may have."
  def max_bytes, do: @max_bytes

  @doc "A name to store the proof under, `{:ok, name}`, when it is a picture that may be stored."
  def name_for(bytes) when bytes in [nil, ""], do: {:error, :proof_required}

  def name_for(bytes) do
    with {:ok, ext} <- Images.check(bytes, @max_bytes), do: {:ok, Images.random_name(ext)}
  end

  @doc "Stores a proof: `:ok` or `{:error, :storage}`."
  def store(organization_id, name, bytes), do: Uploads.put(key(organization_id, name), bytes)

  @doc "The proof's file: `{:ok, path}` or `{:error, :not_found | :storage}`."
  def fetch(organization_id, name), do: Uploads.fetch(key(organization_id, name))

  @doc "Removes a proof whose request couldn't be saved."
  def discard(organization_id, name), do: Uploads.delete(key(organization_id, name))

  @doc "Where the file of a proof is, or would be, on disk."
  def path(organization_id, name), do: Uploads.path(key(organization_id, name))

  defp key(organization_id, name), do: "topup_proofs/#{organization_id}/#{name}"

  def content_type(name), do: MIME.from_path(name)
end
