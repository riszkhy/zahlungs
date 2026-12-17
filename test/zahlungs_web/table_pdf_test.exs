defmodule ZahlungsWeb.TablePdfTest do
  use ExUnit.Case, async: true

  alias ZahlungsWeb.TablePdf

  defp tables(n), do: for(i <- 1..n//1, do: %{number: i, token: "tok#{i}"})

  defp pdf(name, tables), do: IO.iodata_to_binary(TablePdf.render(name, tables))

  test "a valid PDF: header, trailer, and every xref offset points at its object" do
    pdf = pdf("Kedai Contoh", tables(2))

    assert String.starts_with?(pdf, "%PDF-1.4")
    assert String.ends_with?(String.trim_trailing(pdf), "%%EOF")

    [_, startxref] = Regex.run(~r/startxref\s+(\d+)\s+%%EOF/, pdf)
    xref_at = String.to_integer(startxref)
    assert binary_part(pdf, xref_at, 4) == "xref"

    [_, count] = Regex.run(~r/xref\s+0 (\d+)/, pdf)

    offsets =
      Regex.scan(~r/(\d{10}) 00000 n /, pdf)
      |> Enum.map(fn [_, off] -> String.to_integer(off) end)

    assert length(offsets) == String.to_integer(count) - 1

    offsets
    |> Enum.with_index(1)
    |> Enum.each(fn {off, n} ->
      assert binary_part(pdf, off, byte_size("#{n} 0 obj")) == "#{n} 0 obj"
    end)
  end

  test "nine tables to an A4 page" do
    assert pdf("Kedai Contoh", tables(9)) =~ "/Count 1"
    pdf = pdf("Kedai Contoh", tables(10))
    assert pdf =~ "/Count 2"
    assert pdf =~ "/MediaBox [0 0 595.28 841.89]"
    assert pdf =~ "(Meja 10)"
    assert pdf =~ "(Kedai Contoh)"
  end

  test "each table's QR is drawn as squares" do
    assert pdf("Kedai Contoh", tables(1)) =~ ~r/ re\n/
  end

  test "names are escaped and kept to Latin-1" do
    pdf = pdf("Kedai (Pusat) \\ Café ☕", tables(1))
    assert pdf =~ "(Kedai \\(Pusat\\) \\\\ Caf\xE9 ?)"
  end

  test "no tables: one page saying so" do
    pdf = pdf("Kedai Contoh", [])
    assert pdf =~ "/Count 1"
    assert pdf =~ "(Belum ada meja untuk dicetak.)"
  end
end
