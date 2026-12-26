defmodule Zahlungs.ServicesCatalogTest do
  @moduledoc """
  The vendor's catalog: picking products from SBI's price list. No request
  reaches SBI (`Sbi.StubClient`).
  """
  use Zahlungs.DataCase, async: true

  alias Zahlungs.Services
  alias Zahlungs.Services.CatalogCache
  alias Zahlungs.Services.Provider.Sbi.StubClient

  defp d(value), do: Decimal.new(value)

  @pricelist %{
    "Pulsa Reguler" => [
      %{
        "code" => "T10",
        "name" => "THREE 10.000",
        "harga" => 10_150,
        "gangguan" => "Tidak",
        "tersedia" => "Ya"
      }
    ],
    "PLN Prabayar" => [
      %{
        "code" => "PLN20",
        "name" => "PLN 20.000",
        "harga" => 20_775,
        "gangguan" => "Tidak",
        "tersedia" => "Ya"
      },
      %{
        "code" => "PP20",
        "name" => "PLN TOKEN 20.000",
        "harga" => 20_825,
        "gangguan" => "Ya",
        "tersedia" => "Ya"
      }
    ],
    "Telkomsel Data" => [
      %{
        "code" => "TD1",
        "name" => "TSEL DATA 1GB",
        "harga" => "15000",
        "gangguan" => "Tidak",
        "tersedia" => "Tidak"
      }
    ],
    "PPOB" => [
      %{
        "code" => "PLN",
        "name" => "PLN",
        "admin_amount" => 3000,
        "komisi" => 1000,
        "gangguan" => "Tidak",
        "tersedia" => "Ya"
      }
    ]
  }

  describe "search_provider_catalog/2" do
    test "finds SBI's products by every word, with a category hint" do
      StubClient.expect("pricelist", {:ok, 200, @pricelist})

      assert {:ok, items} = Services.search_provider_catalog("sbi", "pln 20.000")
      assert items |> Enum.map(& &1.code) |> Enum.sort() == ["PLN20", "PP20"]

      item = Enum.find(items, &(&1.code == "PLN20"))
      assert %{category_hint: "token_pln", status: "normal"} = item
      assert Decimal.equal?(item.price, d("20775"))
    end

    test "brings each product's brand from SBI's prefix and category" do
      StubClient.expect(
        "pricelist",
        {:ok, 200,
         %{
           "Pulsa Reguler" => [
             %{
               "code" => "S10",
               "name" => "TSEL 10",
               "category" => "TELKOMSEL H2H",
               "prefix" => "TELKOMSEL",
               "harga" => 10_100
             },
             %{
               "code" => "BY10",
               "name" => "BYU 10",
               "category" => "TELKOMSEL BYU",
               "prefix" => "TELKOMSEL",
               "harga" => 10_200
             },
             %{
               "code" => "AX10",
               "name" => "AXIS 10",
               "category" => "AXIS NASIONAL",
               "prefix" => "XL,AXIS",
               "harga" => 10_300
             }
           ],
           "PLN Prabayar" => [
             %{
               "code" => "PLN20",
               "name" => "PLN 20.000",
               "category" => "PLN PRABAYAR",
               "prefix" => "",
               "harga" => 20_775
             }
           ]
         }}
      )

      {:ok, items} = Services.search_provider_catalog("sbi", "")
      brands = Map.new(items, &{&1.code, &1.brand})

      assert brands == %{"S10" => "telkomsel", "BY10" => "byu", "AX10" => "axis", "PLN20" => nil}
    end

    test "tells data, bills and what can't be sold apart" do
      StubClient.expect("pricelist", {:ok, 200, @pricelist})
      {:ok, items} = Services.search_provider_catalog("sbi", "")
      by_code = Map.new(items, &{&1.code, &1})

      assert by_code["T10"].category_hint == "pulsa"
      assert by_code["TD1"].category_hint == "paket_data"
      assert by_code["TD1"].status == "kosong"
      assert by_code["PP20"].status == "gangguan"
      assert %{category_hint: "tagihan", price: nil} = by_code["PLN"]
      assert Decimal.equal?(by_code["PLN"].admin, d("3000"))
      assert Decimal.equal?(by_code["PLN"].commission, d("1000"))
    end

    test "every item of the PPOB group is a Tagihan" do
      pricelist =
        Map.put(
          @pricelist,
          "PPOB",
          for code <- ~w(BPJSKS PDAMSLTG TELKOM PGN PLN) do
            %{
              "code" => code,
              "name" => code,
              "admin_amount" => 2500,
              "gangguan" => "Tidak",
              "tersedia" => "Ya"
            }
          end
        )

      StubClient.expect("pricelist", {:ok, 200, pricelist})
      {:ok, items} = Services.search_provider_catalog("sbi", "")
      ppob = Enum.filter(items, &(&1.code in ~w(BPJSKS PDAMSLTG TELKOM PGN PLN)))

      assert length(ppob) == 5
      assert Enum.all?(ppob, &(&1.category_hint == "tagihan"))
    end

    test "no price list is unavailable" do
      StubClient.expect("pricelist", {:error, :timeout})
      assert Services.search_provider_catalog("sbi", "pln") == {:error, :unavailable}
    end
  end

  test "the cache keeps a catalog for a while" do
    key = "test-#{System.unique_integer([:positive])}"
    loader = fn -> send(self(), :loaded) && {:ok, [:item]} end

    assert CatalogCache.fetch(key, loader, 60_000) == {:ok, [:item]}
    assert CatalogCache.fetch(key, loader, 60_000) == {:ok, [:item]}
    assert_received :loaded
    refute_received :loaded

    assert CatalogCache.fetch(key, fn -> {:error, :down} end, 0) == {:error, :down}
  end
end
