defmodule Zahlungs.LowBalanceLimit do
  @moduledoc """
  The `low_balance_limit` of a prepaid balance, an organization's or the
  platform operator's own at the provider: whole rupiah, 0 to 1.000.000.000.
  """
  import Ecto.Changeset

  def changeset(struct, attrs) do
    struct
    # A blank would otherwise become the default instead of being refused.
    |> cast(attrs, [:low_balance_limit],
      empty_values: [],
      message: fn _field, _meta -> "isi jumlahnya, atau 0" end
    )
    |> validate_required([:low_balance_limit], message: "isi jumlahnya, atau 0")
    |> validate_number(:low_balance_limit,
      greater_than_or_equal_to: 0,
      less_than_or_equal_to: 1_000_000_000,
      message: "harus 0 sampai 1.000.000.000"
    )
    |> validate_change(:low_balance_limit, fn field, limit ->
      if Decimal.integer?(limit), do: [], else: [{field, "harus rupiah bulat, tanpa sen"}]
    end)
  end
end
