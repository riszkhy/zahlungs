defmodule Zahlungs.EncryptionTest do
  use ExUnit.Case, async: true

  alias Plug.Crypto.{KeyGenerator, MessageEncryptor}
  alias Zahlungs.Deposits.Credentials
  alias Zahlungs.Encryption

  test "what is encrypted reads back with the same salt only" do
    encrypted = Encryption.encrypt(<<0, 255, "rahasia">>, "satu")

    refute encrypted =~ "rahasia"
    assert Encryption.decrypt(encrypted, "satu") == {:ok, <<0, 255, "rahasia">>}
    assert Encryption.decrypt(encrypted, "dua") == :error
  end

  test "a changed value, or one never encrypted, is an error" do
    assert Encryption.decrypt("x" <> Encryption.encrypt("rahasia", "satu"), "satu") == :error
    assert Encryption.decrypt("rahasia", "satu") == :error
    assert Encryption.decrypt("", "satu") == :error
  end

  test "mac is stable and differs by salt and value" do
    mac = Encryption.mac("nilai", "satu")

    assert byte_size(mac) == 32
    assert mac == Encryption.mac("nilai", "satu")
    refute mac == Encryption.mac("nilai", "dua")
    refute mac == Encryption.mac("lain", "satu")
  end

  # The keys a deposit account's credentials were stored with before they moved.
  test "credentials stored earlier stay readable" do
    secret =
      Application.fetch_env!(:zahlungs, ZahlungsWeb.Endpoint) |> Keyword.fetch!(:secret_key_base)

    key = &KeyGenerator.generate(secret, &1)

    stored =
      MessageEncryptor.encrypt(
        Jason.encode!(%{"pin" => "123"}),
        key.("deposit credentials"),
        key.("deposit credentials sign")
      )

    assert Credentials.decrypt(stored) == {:ok, %{"pin" => "123"}}
  end
end
