defmodule Zahlungs.Catalog.Photos do
  @moduledoc """
  Product photos on the server's disk (spec
  `docs/superpowers/specs/2026-12-12-foto-produk-design.md`): the one door to
  where they live, so the storage can later move (e.g. to a cloud bucket)
  without touching the pages.

  A photo is accepted by its bytes only (JPEG, PNG or WebP, at most
  `max_bytes/0`), stored under a random name in its organization's folder,
  `<uploads_dir>/products/<organization_id>/<32 hex>.<ext>`, and addressed as
  `/uploads/products/<organization_id>/<32 hex>.<ext>`, which the endpoint
  serves. Only addresses of that exact shape in the organization's own folder
  are ever deleted.
  """

  require Logger

  alias Zahlungs.Images

  @max_bytes 1_000_000
  @address ~r"^/uploads/products/(\d+)/([0-9a-f]{32}\.(?:jpg|png|webp))$"

  @doc "The most bytes one photo may have."
  def max_bytes, do: @max_bytes

  @doc "The folder photos are kept in (absolute)."
  def uploads_dir, do: Path.expand(Application.fetch_env!(:zahlungs, :uploads_dir))

  @doc "The image type of the bytes, judged by their signature only."
  defdelegate detect_type(bytes), to: Images

  @doc """
  Stores the photo for an organization. Returns `{:ok, address}`, or
  `{:error, :invalid_image | :too_large}` without writing anything.
  """
  def store(organization_id, bytes) when is_integer(organization_id) and is_binary(bytes) do
    with {:ok, ext} <- Images.check(bytes, @max_bytes) do
      name = Images.random_name(ext)
      dir = Path.join([uploads_dir(), "products", Integer.to_string(organization_id)])
      File.mkdir_p!(dir)
      File.write!(Path.join(dir, name), bytes)
      {:ok, "/uploads/products/#{organization_id}/#{name}"}
    end
  end

  @doc "Is this an address of a photo stored for the organization?"
  def own?(address, organization_id) when is_binary(address) and is_integer(organization_id) do
    case Regex.run(@address, address) do
      [_, org, _name] -> org == Integer.to_string(organization_id)
      _ -> false
    end
  end

  def own?(_address, _organization_id), do: false

  @doc "The file of a stored photo's address."
  def path(address) do
    [_, org, name] = Regex.run(@address, address)
    Path.join([uploads_dir(), "products", org, name])
  end

  @doc """
  Deletes the organization's stored photo. Anything else (nil, a link, another
  organization's photo, a name the server didn't make) is left alone. A file
  that can't be removed is logged, never raised.
  """
  def delete(address, organization_id) do
    if own?(address, organization_id) do
      case File.rm(path(address)) do
        :ok ->
          :ok

        {:error, :enoent} ->
          :ok

        {:error, reason} ->
          Logger.warning("could not delete photo #{address}: #{inspect(reason)}")
      end
    end

    :ok
  end
end
