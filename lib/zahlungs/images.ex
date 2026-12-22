defmodule Zahlungs.Images do
  @moduledoc """
  What an uploaded picture must be, and the name it is stored under: shared by
  product photos (`Zahlungs.Catalog.Photos`) and transfer proofs
  (`Zahlungs.TopupRequests.Proofs`).
  """

  @doc "The image type of the bytes, judged by their signature only."
  def detect_type(<<0xFF, 0xD8, 0xFF, _::binary>>), do: {:ok, "jpg"}
  def detect_type(<<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A, _::binary>>), do: {:ok, "png"}
  def detect_type(<<"RIFF", _size::binary-size(4), "WEBP", _::binary>>), do: {:ok, "webp"}
  def detect_type(_bytes), do: :error

  @doc "`{:ok, extension}` for a JPEG, PNG or WebP of at most `max_bytes`."
  def check(bytes, max_bytes) when byte_size(bytes) > max_bytes, do: {:error, :too_large}

  def check(bytes, _max_bytes) do
    with :error <- detect_type(bytes), do: {:error, :invalid_image}
  end

  @doc "A random file name: 32 hex digits and the extension."
  def random_name(ext),
    do: Base.encode16(:crypto.strong_rand_bytes(16), case: :lower) <> "." <> ext
end
