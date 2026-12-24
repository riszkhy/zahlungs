defmodule Zahlungs.Catalog.PhotosS3Test do
  @moduledoc """
  A product's photo when files live in S3: nothing is saved that the bucket
  doesn't have, and neither store keeps a photo no product uses.
  """
  use Zahlungs.DataCase, async: false

  import ExUnit.CaptureLog
  import Zahlungs.StoresFixtures

  alias Zahlungs.{Catalog, StubS3}
  alias Zahlungs.Catalog.Photos

  @jpeg <<0xFF, 0xD8, 0xFF, 0xE0>> <> "jpeg"
  @png <<0x89, "PNG", 0x0D, 0x0A, 0x1A, 0x0A>> <> "png"

  setup do: StubS3.turn_on()

  defp with_photo(attrs \\ %{}) do
    attrs = Enum.into(attrs, %{name: "Foto #{System.unique_integer([:positive])}", price: 1000})
    {:ok, product} = Catalog.create_product(store_scope(), attrs, photo: {:upload, @jpeg})
    product
  end

  defp key("/uploads/" <> key), do: key

  test "an uploaded photo is in the bucket under its address" do
    product = with_photo()
    assert product.image_url =~ ~r"^/uploads/products/\d+/[0-9a-f]{32}\.jpg$"
    assert StubS3.objects() == %{key(product.image_url) => @jpeg}
  end

  test "S3 down: the product isn't saved and keeps its photo" do
    product = with_photo()
    StubS3.fail(:put)

    capture_log(fn ->
      assert {:error, changeset} =
               Catalog.update_product(store_scope(), product, %{name: "Baru"},
                 photo: {:upload, @png}
               )

      assert errors_on(changeset).image_url == ["Foto belum bisa disimpan. Coba lagi."]

      assert {:error, _changeset} =
               Catalog.create_product(store_scope(), %{name: "Tanpa foto", price: 1},
                 photo: {:upload, @png}
               )
    end)

    saved = Catalog.get_product!(store_scope(), product.id)
    assert {saved.name, saved.image_url} == {product.name, product.image_url}
    assert StubS3.objects() == %{key(product.image_url) => @jpeg}
    assert File.exists?(Photos.path(product.image_url))
  end

  test "a save refused by the database takes the new photo out of both again" do
    with_photo(%{barcode: "899000000001"})
    product = with_photo()

    assert {:error, _changeset} =
             Catalog.update_product(store_scope(), product, %{barcode: "899000000001"},
               photo: {:upload, @png}
             )

    assert map_size(StubS3.objects()) == 2
    assert StubS3.objects()[key(product.image_url)] == @jpeg

    [{:put, new}] = for {:put, key} = request <- StubS3.requests(), key =~ "png", do: request
    refute File.exists?(Zahlungs.Uploads.path(new))
  end

  test "a save that crashes takes the new photo out of both again" do
    product = with_photo()
    gone = %{store_scope() | store: %{default_store() | id: 0}}

    assert_raise Ecto.ConstraintError, fn ->
      Catalog.update_product(gone, product, %{stock: 5}, photo: {:upload, @png})
    end

    assert Map.keys(StubS3.objects()) == [key(product.image_url)]
    assert [new] = for({:put, key} <- StubS3.requests(), key =~ "png", do: key)
    refute File.exists?(Zahlungs.Uploads.path(new))
  end

  test "nothing is uploaded for a form that isn't valid" do
    product = with_photo()
    before = StubS3.requests()

    assert {:error, _changeset} =
             Catalog.update_product(store_scope(), product, %{name: ""}, photo: {:upload, @png})

    assert StubS3.requests() == before
  end

  test "replacing and removing take the old photo out of the bucket" do
    product = with_photo()
    {:ok, second} = Catalog.update_product(store_scope(), product, %{}, photo: {:upload, @png})
    assert Map.keys(StubS3.objects()) == [key(second.image_url)]

    {:ok, _third} = Catalog.update_product(store_scope(), second, %{}, photo: :remove)
    assert StubS3.objects() == %{}
  end

  test "a bucket that won't delete doesn't fail the save" do
    product = with_photo()
    StubS3.fail(:delete)

    capture_log(fn ->
      assert {:ok, %{image_url: nil}} =
               Catalog.update_product(store_scope(), product, %{}, photo: :remove)
    end)
  end

  describe "fetch/1" do
    test "a photo only the bucket has, for any organization's product, a deleted one's too" do
      product = with_photo()
      {:ok, _} = Catalog.delete_product(product)
      File.rm!(Photos.path(product.image_url))
      Zahlungs.Repo.put_org_id(nil)

      assert {:ok, path} = Photos.fetch(product.image_url)
      assert File.read!(path) == @jpeg
    end

    test "an address no product has is never asked for" do
      made_up = "/uploads/products/#{default_org().id}/#{String.duplicate("a", 32)}.jpg"
      StubS3.store(key(made_up), @jpeg)

      assert Photos.fetch(made_up) == {:error, :not_found}
      assert Photos.fetch("/uploads/products/1/../x.jpg") == {:error, :not_found}
      assert StubS3.requests() == []
    end

    test "another organization's folder doesn't open with this one's address" do
      product = with_photo()
      other = organization_fixture()
      name = Path.basename(product.image_url)

      assert Photos.fetch("/uploads/products/#{other.id}/#{name}") == {:error, :not_found}
    end
  end
end
