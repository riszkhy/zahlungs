defmodule Zahlungs.CentralServices.Account do
  @moduledoc """
  The platform operator's account at the service provider: one row, id 1, with
  the credentials encrypted (`Zahlungs.Deposits.Credentials`), and what the
  provider last said its balance is (`Zahlungs.CentralServices.ProviderBalance`).
  """
  use Ecto.Schema
  import Ecto.Changeset

  alias Zahlungs.Deposits.Credentials
  alias Zahlungs.Services.Provider

  @primary_key {:id, :id, autogenerate: false}
  schema "central_service_accounts" do
    field :provider, :string
    field :credentials, :binary, redact: true
    field :low_balance_limit, :decimal, default: Decimal.new(500_000)
    field :balance, :decimal
    field :balance_checked_at, :naive_datetime
    field :balance_failing_since, :naive_datetime
    field :balance_error, :string
    # What an organization adds to harga usaha on products its admin hasn't set;
    # nil: those aren't sold.
    field :default_margin, :decimal

    timestamps()
  end

  @doc """
  `attrs`: `"provider"` and `"credentials"`, a map. A blank credential keeps
  what `stored` has, for the same provider only.
  """
  def changeset(stored, attrs) do
    changeset =
      %__MODULE__{id: 1}
      |> cast(attrs, [:provider])
      |> validate_required([:provider], message: "pilih penyedia")

    case Provider.adapter(get_field(changeset, :provider)) do
      {:ok, adapter} -> put_credentials(changeset, adapter, kept(stored, changeset), attrs)
      :error -> add_provider_error(changeset)
    end
  end

  @max_default_margin 100_000

  @doc "Changes only the default margin: whole rupiah, or blank for none."
  def default_margin_changeset(%__MODULE__{} = account, attrs) do
    account
    |> cast(attrs, [:default_margin],
      message: fn _field, _meta -> "isi jumlahnya, atau kosongkan" end
    )
    |> validate_number(:default_margin,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: @max_default_margin,
      message: "harus 0 sampai 100.000"
    )
    |> validate_change(:default_margin, fn field, margin ->
      if Decimal.integer?(margin), do: [], else: [{field, "harus rupiah bulat, tanpa sen"}]
    end)
  end

  defp add_provider_error(%{valid?: false} = changeset), do: changeset
  defp add_provider_error(changeset), do: add_error(changeset, :provider, "pilih penyedia")

  defp kept(%__MODULE__{provider: provider, credentials: encrypted}, changeset) do
    with true <- provider == get_field(changeset, :provider),
         {:ok, credentials} <- Credentials.decrypt(encrypted) do
      credentials
    else
      _ -> %{}
    end
  end

  defp kept(nil, _changeset), do: %{}

  defp put_credentials(changeset, adapter, kept, attrs) do
    entered = attrs["credentials"] || %{}
    keys = for {key, _label} <- adapter.credential_fields(), do: key

    credentials =
      Map.new(keys, &{&1, if(blank?(entered[&1]), do: kept[&1], else: entered[&1])})

    if Enum.any?(Map.values(credentials), &blank?/1),
      do: add_error(changeset, :credentials, "lengkapi kredensial penyedia"),
      else: put_change(changeset, :credentials, Credentials.encrypt(credentials))
  end

  defp blank?(value), do: not is_binary(value) or String.trim(value) == ""
end
