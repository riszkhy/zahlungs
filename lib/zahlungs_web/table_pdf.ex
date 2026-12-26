defmodule ZahlungsWeb.TablePdf do
  @moduledoc """
  A store's table QR codes as an A4 PDF, nine tables to a page in a 3 × 3 grid:
  each card has the store's name, "Meja N", the QR code and a hint, inside a
  dashed cutting line. Written by hand (no PDF library): the QR is drawn as
  vector squares from `eqrcode`'s matrix, the text in the standard Helvetica
  fonts (Latin-1; other characters become "?").
  """

  alias ZahlungsWeb.TableQr

  @width 595.28
  @height 841.89
  @margin 28.35
  @gap 14
  @cols 3
  @rows 3
  @per_page @cols * @rows
  @card_w (@width - 2 * @margin - (@cols - 1) * @gap) / @cols
  @card_h (@height - 2 * @margin - (@rows - 1) * @gap) / @rows
  @qr 128
  @quiet 4

  @doc "The PDF of `tables` (maps with `number` and `token`) as iodata."
  def render(store_name, tables) do
    pages =
      case Enum.chunk_every(tables, @per_page) do
        [] -> [empty_page()]
        chunks -> Enum.map(chunks, &page(store_name, &1))
      end

    document(pages)
  end

  ## Pages

  defp empty_page,
    do: text("F1", 12, @margin, @height - @margin - 12, "Belum ada meja untuk dicetak.")

  defp page(store_name, tables) do
    tables
    |> Enum.with_index()
    |> Enum.map(fn {table, i} -> card(store_name, table, rem(i, @cols), div(i, @cols)) end)
  end

  defp card(store_name, table, col, row) do
    x = @margin + col * (@card_w + @gap)
    top = @height - @margin - row * (@card_h + @gap)
    bottom = top - @card_h
    qx = x + (@card_w - @qr) / 2
    qy = top - 56 - @qr

    [
      "[3 3] 0 d 0.6 G 0.5 w ",
      rect(x, bottom, @card_w, @card_h),
      " re S [] 0 d 0 G\n",
      text("F1", 9, x + 12, top - 20, String.slice(store_name, 0, 40)),
      text("F2", 20, x + 12, top - 44, "Meja #{table.number}"),
      qr(TableQr.url(table.token), qx, qy),
      text("F1", 8, x + 12, bottom + 14, "Pindai dengan kamera HP untuk memesan")
    ]
  end

  # Every dark module as a filled square, with a quiet zone around the code.
  defp qr(url, qx, qy) do
    %EQRCode.Matrix{matrix: matrix} = EQRCode.encode(url)
    rows = Tuple.to_list(matrix)
    size = length(rows)
    module = @qr / (size + 2 * @quiet)

    squares =
      for {row, r} <- Enum.with_index(rows),
          {1, c} <- row |> Tuple.to_list() |> Enum.with_index() do
        [
          rect(qx + (c + @quiet) * module, qy + @qr - (r + @quiet + 1) * module, module, module),
          " re\n"
        ]
      end

    ["0 g\n", squares, "f\n"]
  end

  defp rect(x, y, w, h), do: Enum.map_join([x, y, w, h], " ", &num/1)

  defp text(font, size, x, y, string),
    do: [
      "BT /",
      font,
      " ",
      num(size),
      " Tf ",
      num(x),
      " ",
      num(y),
      " Td (",
      escape(string),
      ") Tj ET\n"
    ]

  defp num(n) when is_integer(n), do: Integer.to_string(n)
  defp num(n), do: :erlang.float_to_binary(n * 1.0, decimals: 2)

  # Latin-1 bytes (WinAnsi for these characters), "?" for the rest, with the
  # string delimiters escaped.
  defp escape(string) do
    for <<cp::utf8 <- string>>, into: "" do
      case cp do
        ?( -> "\\("
        ?) -> "\\)"
        ?\\ -> "\\\\"
        cp when cp < 32 -> " "
        cp when cp < 256 -> <<cp>>
        _ -> "?"
      end
    end
  end

  ## Document

  defp document(pages) do
    page_count = length(pages)
    page_ids = for i <- 0..(page_count - 1), do: 5 + 2 * i

    objects =
      [
        "<< /Type /Catalog /Pages 2 0 R >>",
        "<< /Type /Pages /Kids [#{Enum.map_join(page_ids, " ", &"#{&1} 0 R")}] /Count #{page_count} >>",
        font("Helvetica"),
        font("Helvetica-Bold")
      ] ++ Enum.flat_map(Enum.zip(page_ids, pages), &page_objects/1)

    header = "%PDF-1.4\n%\xE2\xE3\xCF\xD3\n"

    {body, offsets, _} =
      objects
      |> Enum.with_index(1)
      |> Enum.reduce({[], [], byte_size(header)}, fn {object, n}, {body, offsets, at} ->
        bin = IO.iodata_to_binary(["#{n} 0 obj\n", object, "\nendobj\n"])
        {[body, bin], [at | offsets], at + byte_size(bin)}
      end)

    xref_at = byte_size(header) + IO.iodata_length(body)
    count = length(objects) + 1

    xref = [
      "xref\n0 #{count}\n",
      "0000000000 65535 f \n",
      offsets
      |> Enum.reverse()
      |> Enum.map(&[String.pad_leading("#{&1}", 10, "0"), " 00000 n \n"])
    ]

    trailer = "trailer\n<< /Size #{count} /Root 1 0 R >>\nstartxref\n#{xref_at}\n%%EOF\n"

    [header, body, xref, trailer]
  end

  defp font(name),
    do: "<< /Type /Font /Subtype /Type1 /BaseFont /#{name} /Encoding /WinAnsiEncoding >>"

  defp page_objects({id, content}) do
    stream = IO.iodata_to_binary(content)

    [
      "<< /Type /Page /Parent 2 0 R /MediaBox [0 0 #{num(@width)} #{num(@height)}] " <>
        "/Resources << /Font << /F1 3 0 R /F2 4 0 R >> >> /Contents #{id + 1} 0 R >>",
      ["<< /Length #{byte_size(stream)} >>\nstream\n", stream, "\nendstream"]
    ]
  end
end
