defmodule Zahlungs.CentralServicesFixtures do
  @moduledoc "The platform operator's SBI account and products, with made-up data."

  alias Zahlungs.{CentralServices, Repo}

  @credentials %{"member_id" => "M1", "pin" => "4711", "password" => "rahasia-uji"}

  def credentials, do: @credentials

  @doc "SBI's public price list, for the stub client."
  def pricelist do
    %{
      "Pulsa Reguler" => [
        %{
          "code" => "T10",
          "name" => "THREE 10.000",
          "category" => "THREE",
          "prefix" => "THREE",
          "harga" => 10_150,
          "gangguan" => "Tidak",
          "tersedia" => "Ya"
        }
      ],
      "PPOB" => [
        %{"code" => "PLNX", "name" => "PLN CONTOH", "admin_amount" => 2500, "gangguan" => "Tidak"}
      ]
    }
  end

  @doc """
  Makes the stub client answer price questions: `%{code => price | {price, status}}`,
  the status "gangguan" or "kosong". A code left out gets no answer.
  """
  def sbi_prices(prices) do
    Zahlungs.Services.Provider.Sbi.StubClient.respond("price", fn %{"product_code" => code} ->
      case prices[code] do
        nil -> {:error, :timeout}
        {price, status} -> price_answer(price, status)
        price -> price_answer(price, "normal")
      end
    end)
  end

  defp price_answer(price, status) do
    yes = &if(status == &1, do: "Ya", else: "Tidak")

    {:ok, 200,
     %{"data" => %{"harga" => price, "gangguan" => yes.("gangguan"), "kosong" => yes.("kosong")}}}
  end

  @doc """
  Empties the operator's account and products, inside the test's transaction:
  the database may already have real ones.
  """
  def clear_central_services do
    Repo.delete_all("central_service_products")
    Repo.delete_all("central_service_accounts")
    :ok
  end

  def central_account_fixture(operator) do
    {:ok, account} =
      CentralServices.save_account(operator, %{
        "provider" => "sbi",
        "credentials" => @credentials
      })

    account
  end

  @doc "Pulsa, cost 10.150, margin 250 (harga usaha 10.400) unless told otherwise."
  def central_product_fixture(operator, attrs \\ %{}) do
    n = System.unique_integer([:positive])

    {:ok, product} =
      CentralServices.create_product(
        operator,
        Enum.into(attrs, %{
          "name" => "Pulsa Contoh #{n}",
          "category" => "pulsa",
          "provider_code" => "T#{n}",
          "cost" => "10150",
          "margin_value" => "250"
        })
      )

    product
  end

  @doc "A bill: SBI's admin 2.500 and the operator's fee 500, both per month."
  def central_bill_fixture(operator, attrs \\ %{}) do
    central_product_fixture(
      operator,
      Enum.into(attrs, %{
        "name" => "Tagihan Contoh",
        "category" => "tagihan",
        "cost" => "2500",
        "margin_value" => "500"
      })
    )
  end
end
