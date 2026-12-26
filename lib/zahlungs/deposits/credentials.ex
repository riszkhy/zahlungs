defmodule Zahlungs.Deposits.Credentials do
  @moduledoc """
  Encrypts a deposit account's provider credentials for the database
  (`Zahlungs.Encryption`).
  """

  alias Zahlungs.Encryption

  # Never change it: what is stored couldn't be read any more.
  @salt "deposit credentials"

  @doc "The credentials map, encrypted."
  def encrypt(credentials) when is_map(credentials),
    do: credentials |> Jason.encode!() |> Encryption.encrypt(@salt)

  @doc "The credentials map, or `:error` for a value that wasn't encrypted with this key."
  def decrypt(nil), do: {:ok, %{}}

  def decrypt(encrypted) when is_binary(encrypted) do
    with {:ok, json} <- Encryption.decrypt(encrypted, @salt),
         {:ok, %{} = credentials} <- Jason.decode(json) do
      {:ok, credentials}
    else
      _ -> :error
    end
  end
end
