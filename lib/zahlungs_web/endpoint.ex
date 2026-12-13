defmodule ZahlungsWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :zahlungs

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
  # served, from the folder configured at runtime; anything else under
  # /uploads falls through to the router's 404.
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

  @photo_path ~r"^/uploads/products/\d+/[0-9a-f]{32}\.(?:jpg|jpeg|png|webp)$"

  @doc false
  def serve_photo(%Plug.Conn{request_path: path} = conn, _opts) do
    if Regex.match?(@photo_path, path) do
      opts =
        Plug.Static.init(
          at: "/uploads",
          from: Zahlungs.Catalog.Photos.uploads_dir(),
          gzip: false,
          headers: %{"x-content-type-options" => "nosniff"}
        )

      Plug.Static.call(conn, opts)
    else
      conn
    end
  end
end
