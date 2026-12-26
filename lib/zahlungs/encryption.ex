defmodule Zahlungs.Encryption do
  @moduledoc """
  Encrypts what the database keeps but must not show, with keys derived from the
  endpoint's `secret_key_base` and a salt of its own for each purpose. Changing
  that secret makes everything stored this way unreadable (see
  `docs/DEPLOYMENT.md`).
  """

  alias Plug.Crypto.{KeyGenerator, MessageEncryptor}

  @doc "`value`, encrypted and signed."
  def encrypt(value, salt) when is_binary(value),
    do: MessageEncryptor.encrypt(value, key(salt), key(salt <> " sign"))

  @doc "The value again, or `:error` when it wasn't encrypted with this salt and secret."
  def decrypt(encrypted, salt) when is_binary(encrypted),
    do: MessageEncryptor.decrypt(encrypted, key(salt), key(salt <> " sign"))

  @doc "A keyed hash (HMAC-SHA256): the same for the same value, and useless without the secret."
  def mac(value, salt) when is_binary(value), do: :crypto.mac(:hmac, :sha256, key(salt), value)

  defp key(salt) do
    :zahlungs
    |> Application.fetch_env!(ZahlungsWeb.Endpoint)
    |> Keyword.fetch!(:secret_key_base)
    |> KeyGenerator.generate(salt)
  end
end
