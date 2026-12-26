defmodule ZahlungsWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :zahlungs

  alias Zahlungs.Catalog.Photos

  # The session will be stored in the cookie and signed,
  # this means its contents can be read but not tampered with.
  # Set :encryption_salt if you would also like to encrypt it.
  @session_options [
    store: :cookie,
    key: "_zahlungs_key",
    signing_salt: "PQiFey9T"
  ]

  socket "/socket", ZahlungsWeb.UserSocket,
    websocket: true,
    longpoll: false

  socket "/live", Phoenix.LiveView.Socket, websocket: [connect_info: [session: @session_options]]

  # Serve at "/" the static files from "priv/static" directory.
  #
  # You should set gzip to true if you are running phx.digest
  # when deploying your static files in production.
  plug Plug.Static,
    at: "/",
    from: :zahlungs,
    gzip: false,
    only: ~w(assets fonts images favicon.ico robots.txt)

  # Uploaded product photos (Zahlungs.Catalog.Photos), public like the files
  # above: their names are random. Only the exact shape the server writes is
  # served, from the folder configured at runtime (fetched from S3 first when
  # only that has it); anything else under /uploads falls through to the
  # router's 404.
  plug :serve_photo

  # Code reloading can be explicitly enabled under the
  # :code_reloader configuration of your endpoint.
  if code_reloading? do
    socket "/phoenix/live_reload/socket", Phoenix.LiveReloader.Socket
    plug Phoenix.LiveReloader
    plug Phoenix.CodeReloader
    plug Phoenix.Ecto.CheckRepoStatus, otp_app: :zahlungs
  end

  plug Phoenix.LiveDashboard.RequestLogger,
    param_key: "request_logger",
    cookie_key: "request_logger"

  plug Plug.RequestId
  plug Plug.Telemetry, event_prefix: [:phoenix, :endpoint]

  plug Plug.Parsers,
    parsers: [:urlencoded, :multipart, :json],
    pass: ["*/*"],
    json_decoder: Phoenix.json_library()

  plug Plug.MethodOverride
  plug Plug.Head
  plug Plug.Session, @session_options
  plug ZahlungsWeb.Router

  @doc false
  def serve_photo(%Plug.Conn{request_path: "/uploads/" <> _, method: method} = conn, _opts)
      when method in ["GET", "HEAD"] do
    case Photos.fetch(conn.request_path) do
      {:ok, _path} ->
        opts =
          Plug.Static.init(
            at: "/uploads",
            from: Photos.uploads_dir(),
            gzip: false,
            headers: %{"x-content-type-options" => "nosniff"}
          )

        Plug.Static.call(conn, opts)

      {:error, :not_found} ->
        conn

      # Not kept by the browser: the photo is there, S3 just doesn't answer.
      {:error, :storage} ->
        conn
        |> Plug.Conn.put_resp_header("cache-control", "no-store")
        |> Plug.Conn.send_resp(503, "")
        |> Plug.Conn.halt()
    end
  end

  def serve_photo(conn, _opts), do: conn
end
