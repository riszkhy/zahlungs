defmodule Zahlungs.CentralServicesFixtures do
  @moduledoc "The platform operator's SBI account and products, with made-up data."

  alias Zahlungs.{CentralServices, Repo}

  @credentials %{"member_id" => "M1", "pin" => "4711", "password" => "rahasia-uji"}

  def credentials, do: @credentials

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
end
