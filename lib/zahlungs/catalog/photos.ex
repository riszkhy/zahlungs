defmodule Zahlungs.Catalog.Photos do
  @moduledoc """
  Product photos (spec
  `docs/superpowers/specs/2026-12-12-foto-produk-design.md`): what a photo must
  be, its address, and whose it is. `Zahlungs.Uploads` keeps the files, on the
  server's disk or in an S3 bucket.

  A photo is accepted by its bytes only (JPEG, PNG or WebP, at most
  `max_bytes/0`), stored under a random name in its organization's folder,
  `products/<organization_id>/<32 hex>.<ext>`, and addressed as
  `/uploads/products/<organization_id>/<32 hex>.<ext>`, which the endpoint
  serves. Only addresses of that exact shape in the organization's own folder
  are ever deleted.
  """

  import Ecto.Query, only: [from: 2]

  alias Zahlungs.Catalog.Product
  alias Zahlungs.{Images, Repo, Uploads}

  @max_bytes 1_000_000
  @address ~r"\A/uploads/(products/(\d{1,18})/[0-9a-f]{32}\.(?:jpg|png|webp))\z"

  @doc "The most bytes one photo may have."
  def max_bytes, do: @max_bytes

  @doc "The folder photos are kept in (absolute)."
  defdelegate uploads_dir, to: Uploads, as: :dir

  @doc "The image type of the bytes, judged by their signature only."
  defdelegate detect_type(bytes), to: Images

  @doc """
  Stores the photo for an organization. Returns `{:ok, address}`, or
  `{:error, :invalid_image | :too_large | :storage}` with nothing stored.
  """
  def store(organization_id, bytes) when is_integer(organization_id) and is_binary(bytes) do
    with {:ok, ext} <- Images.check(bytes, @max_bytes),
         key = "products/#{organization_id}/#{Images.random_name(ext)}",
         :ok <- Uploads.put(key, bytes) do
      {:ok, "/uploads/" <> key}
    end
  end

  @doc "Is this an address of a photo stored for the organization?"
  def own?(address, organization_id) when is_binary(address) and is_integer(organization_id) do
    case Regex.run(@address, address) do
      [_, _key, org] -> org == Integer.to_string(organization_id)
      _ -> false
    end
  end

  def own?(_address, _organization_id), do: false

  @doc "Where the file of a stored photo's address is, or would be, on disk."
  def path(address), do: address |> key() |> Uploads.path()

  @doc """
  The file of a photo to serve, to anyone: `{:ok, path}`,
  `{:error, :not_found}`, or `{:error, :storage}` when S3 doesn't answer. S3 is
  asked only for an address some product has (any organization's, a deleted
  one's too), so made-up addresses cost no request.
  """
  def fetch(address) do
    with [_, key, org] <- Regex.run(@address, address),
         true <- File.regular?(Uploads.path(key)) or (Uploads.s3() != nil and used?(address, org)) do
      Uploads.fetch(key)
    else
      _ -> {:error, :not_found}
    end
  end

  @doc """
  Deletes the organization's stored photo. Anything else (nil, a link, another
  organization's photo, a name the server didn't make) is left alone. A file
  that can't be removed is logged, never raised.
  """
  def delete(address, organization_id) do
    if own?(address, organization_id), do: address |> key() |> Uploads.delete()
    :ok
  end

  defp key(address) do
    [_, key, _org] = Regex.run(@address, address)
    key
  end

  defp used?(address, org) do
    org_id = String.to_integer(org)

    Repo.exists?(
      from(p in Product, where: p.organization_id == ^org_id and p.image_url == ^address),
      skip_org_id: true
    )
  end
end
