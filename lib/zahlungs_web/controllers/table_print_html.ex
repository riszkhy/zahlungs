defmodule ZahlungsWeb.TablePrintHTML do
  use ZahlungsWeb, :html

  alias ZahlungsWeb.TableQr

  embed_templates "table_print_html/*"
end
