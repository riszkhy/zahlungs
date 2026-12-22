defmodule Zahlungs.TopupRequests.Proofs do
  @moduledoc """
  Transfer proofs on the server's disk:
  `<uploads_dir>/topup_proofs/<organization_id>/<32 hex>.<ext>`. They show
  people's names and account numbers, so unlike product photos they have no
  public address: only `ZahlungsWeb.TopupProofController` hands them out. They
  are financial records and are never deleted.
  """

  alias Zahlungs.Images

  @max_bytes 2_000_000

  @doc "The most bytes one proof may have."
  def max_bytes, do: @max_bytes

  @doc "A name to store the proof under, `{:ok, name}`, when it is a picture that may be stored."
  def name_for(bytes) when bytes in [nil, ""], do: {:error, :proof_required}

  def name_for(bytes) do
    with {:ok, ext} <- Images.check(bytes, @max_bytes), do: {:ok, Images.random_name(ext)}
  end

  def write!(organization_id, name, bytes) do
    path = path(organization_id, name)
    File.mkdir_p!(Path.dirname(path))
    File.write!(path, bytes)
  end

  @doc "Removes a proof whose request couldn't be saved."
  def discard(organization_id, name), do: File.rm(path(organization_id, name))

  @doc "The file of a proof."
  def path(organization_id, name) do
    dir = Path.expand(Application.fetch_env!(:zahlungs, :uploads_dir))
    Path.join([dir, "topup_proofs", Integer.to_string(organization_id), name])
  end

  def content_type(name), do: MIME.from_path(name)
end
