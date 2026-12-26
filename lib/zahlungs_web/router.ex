defmodule ZahlungsWeb.Router do
  use ZahlungsWeb, :router

  import ZahlungsWeb.UserAuth

  pipeline :browser do
    plug :accepts, ["html"]
    plug :fetch_session
    plug :fetch_live_flash
    plug :put_root_layout, html: {ZahlungsWeb.Layouts, :root}
    plug :protect_from_forgery
    plug :put_secure_browser_headers
    plug :fetch_current_user
  end

  pipeline :api do
    plug :accepts, ["json"]
  end

  scope "/", ZahlungsWeb do
    pipe_through :browser

    get "/", PageController, :index
  end

  # Other scopes may use custom stacks.
  # PPOB providers report results here; the token picks the deposit account
  # and the adapter checks the signature (no session, no CSRF token).
  scope "/api", ZahlungsWeb do
    pipe_through :api

    post "/ppob/callback", PpobCallbackController, :create_by_ref
    post "/ppob/callback/:token", PpobCallbackController, :create
  end

  # Enables LiveDashboard only for development
  #
  # If you want to use the LiveDashboard in production, you should put
  # it behind authentication and allow only admins to access it.
  # If your application does not have an admins-only section yet,
  # you can use Plug.BasicAuth to set up some basic authentication
  # as long as you are also using SSL (which you should anyway).
  if Application.compile_env(:zahlungs, :env) in [:dev, :test] do
    import Phoenix.LiveDashboard.Router

    scope "/" do
      pipe_through :browser
      live_dashboard "/dashboard", metrics: ZahlungsWeb.Telemetry, ecto_repos: [Zahlungs.Repo]

      # Emails sent through the Local adapter in development can be read here.
      forward "/dev/mailbox", Plug.Swoosh.MailboxPreview
    end
  end

  ## Authentication routes

  scope "/", ZahlungsWeb do
    pipe_through [:browser, :redirect_if_user_is_authenticated, :put_session_layout]

    get "/signup", SignupController, :new
    post "/signup", SignupController, :create
    get "/signup/pending", SignupController, :pending
    get "/users/log_in", UserSessionController, :new
    post "/users/log_in", UserSessionController, :create
    get "/users/log_in/code", UserSessionCodeController, :new
    post "/users/log_in/code", UserSessionCodeController, :create
    delete "/users/log_in/code", UserSessionCodeController, :delete
    get "/users/reset_password", UserResetPasswordController, :new
    post "/users/reset_password", UserResetPasswordController, :create
    get "/users/reset_password/:token", UserResetPasswordController, :edit
    put "/users/reset_password/:token", UserResetPasswordController, :update
  end

  scope "/", ZahlungsWeb do
    pipe_through [:browser, :require_authenticated_user]

    live_session :require_authenticated_user,
      on_mount: [{ZahlungsWeb.UserAuth, :ensure_authenticated}] do
      live "/home", HomeLive, :index
      live "/catalog", CatalogLive, :index
      live "/cashier", CashierLive, :index
      live "/barista", BaristaLive, :index
      live "/services", ServiceLive.Index, :index
      live "/services/history", ServiceLive.History, :index
      live "/commissions", CommissionLive, :index
      live "/sales", SalesLive.Index, :index
      live "/sales/:id", SalesLive.Index, :show
      live "/shifts", ShiftLive.Index, :index
      live "/shifts/:id", ShiftLive.Index, :show
    end

    get "/sales/:id/receipt", ReceiptController, :show
    get "/shifts/:id/print", ShiftReportController, :show
    get "/services/:id/receipt", ServiceReceiptController, :show
    get "/customer_payments/:id/receipt", CustomerPaymentReceiptController, :show

    get "/users/settings", UserSettingsController, :edit
    put "/users/settings", UserSettingsController, :update
    get "/users/settings/confirm_email/:token", UserSettingsController, :confirm_email

    get "/users/two_factor", TwoFactorController, :show
    post "/users/two_factor/setup", TwoFactorController, :start
    get "/users/two_factor/setup", TwoFactorController, :setup
    post "/users/two_factor/enable", TwoFactorController, :enable
    post "/users/two_factor/recovery_codes", TwoFactorController, :recovery_codes
    delete "/users/two_factor", TwoFactorController, :delete
  end

  ## Platform operator routes (role superadmin: belongs to no organization)

  scope "/platform", ZahlungsWeb do
    pipe_through [:browser, :require_platform_admin]

    get "/balance-requests/:id/proof", TopupProofController, :show
    put "/profile/password", PlatformPasswordController, :update

    get "/two_factor", TwoFactorController, :show
    post "/two_factor/setup", TwoFactorController, :start
    get "/two_factor/setup", TwoFactorController, :setup
    post "/two_factor/enable", TwoFactorController, :enable
    post "/two_factor/recovery_codes", TwoFactorController, :recovery_codes
    delete "/two_factor", TwoFactorController, :delete

    live_session :require_platform_admin,
      on_mount: [
        {ZahlungsWeb.UserAuth, :ensure_platform_admin},
        ZahlungsWeb.ProviderBalanceBar
      ] do
      live "/organizations", PlatformLive.Organizations, :index
      live "/balances", PlatformLive.Balances, :index
      live "/balances/account", PlatformLive.TopupAccounts, :index
      live "/balances/:id", PlatformLive.Balances, :show
      live "/balances/:id/deposits", PlatformLive.Deposits, :index
      live "/balances/:id/deposits/:account_id", PlatformLive.Deposits, :edit
      live "/services", PlatformLive.CentralServices, :index
      live "/services/new", PlatformLive.CentralServices, :new
      live "/services/account", PlatformLive.CentralAccount, :index
      live "/services/transactions", PlatformLive.CentralTransactions, :index
      live "/services/reconcile", PlatformLive.CentralReconcile, :index
      live "/services/profit", PlatformLive.CentralProfit, :index
      live "/services/copy", PlatformLive.CentralCopy, :index
      live "/services/copy/:id", PlatformLive.CentralCopy, :show
      live "/services/:id/edit", PlatformLive.CentralServices, :edit
      live "/monitoring", PlatformLive.Monitoring, :index
      live "/brands", PlatformLive.Brands, :index
      live "/profile", PlatformLive.Profile, :index
    end
  end

  ## Admin-only routes

  scope "/", ZahlungsWeb do
    pipe_through [:browser, :require_authenticated_user, :require_admin_user]

    post "/stores/select", StoreSelectionController, :update
    get "/admin/services/export.xlsx", ServiceProductExportController, :show
    get "/admin/stores/:id/tables/print", TablePrintController, :show
    get "/admin/stores/:id/tables/pdf", TablePrintController, :pdf
    get "/reports/daily-z/print", DailyZReportController, :show

    get "/admin/service-balance/requests/:id/proof", TopupProofController, :show

    live_session :require_admin_user,
      on_mount: [{ZahlungsWeb.UserAuth, :ensure_admin}] do
      live "/products", ProductLive.Index, :index
      live "/products/new", ProductLive.Index, :new
      live "/products/options", OptionGroupLive.Index, :index
      live "/products/options/new", OptionGroupLive.Index, :new
      live "/products/options/:id/edit", OptionGroupLive.Index, :edit
      live "/products/:id/edit", ProductLive.Index, :edit

      live "/categories", CategoryLive.Index, :index
      live "/categories/new", CategoryLive.Index, :new
      live "/categories/:id/edit", CategoryLive.Index, :edit

      live "/admin/users", UserLive.Index, :index
      live "/admin/users/new", UserLive.Index, :new

      live "/admin/stores", StoreLive.Index, :index
      live "/admin/stores/register", StoreLive.Register, :new
      live "/admin/stores/:id/edit", StoreLive.Index, :edit
      live "/admin/stores/:id/tables", TableLive.Index, :index
      live "/admin/stores/:id/screen", StoreLive.Screen, :index
      live "/admin/logins", LoginLive.Index, :index

      live "/admin/suppliers", SupplierLive.Index, :index
      live "/admin/suppliers/new", SupplierLive.Index, :new
      live "/admin/suppliers/:id/edit", SupplierLive.Index, :edit

      live "/admin/customers", CustomerLive.Index, :index
      live "/admin/customers/new", CustomerLive.Index, :new
      live "/admin/customers/:id/edit", CustomerLive.Index, :edit
      live "/admin/customers/:id", CustomerLive.Show, :show

      live "/admin/payment-methods", PaymentMethodLive, :index

      live "/admin/promotions", PromotionLive.Index, :index
      live "/admin/promotions/new", PromotionLive.Index, :new
      live "/admin/promotions/:id/edit", PromotionLive.Index, :edit

      live "/admin/services", ServiceProductLive.Index, :index
      live "/admin/services/central", ServiceProductLive.Central, :index
      live "/admin/services/commission", ServiceCommissionLive, :index
      live "/admin/services/new", ServiceProductLive.Index, :new
      live "/admin/services/:id/edit", ServiceProductLive.Index, :edit
      live "/admin/deposits", DepositLive.Index, :index
      live "/admin/deposits/:id", DepositLive.Index, :show
      live "/admin/deposits/:id/reconcile", DepositLive.Reconcile, :index
      live "/admin/service-balance", ServiceWalletLive, :index

      live "/reports/sales", ReportLive.Index, :index
      live "/reports/stock", ReportLive.Stock, :index
      live "/reports/consignment", ReportLive.Consignment, :index
      live "/reports/services", ReportLive.Services, :index
      live "/reports/commissions", ReportLive.Commissions, :index
      live "/reports/receivables", ReportLive.Receivables, :index
      live "/reports/daily-z", ReportLive.DailyZ, :index
    end
  end

  # A table's order page, opened from its QR code: no login.
  scope "/m", ZahlungsWeb do
    pipe_through [:browser]

    get "/:token", TableOrderController, :show
    post "/:token", TableOrderController, :create
  end

  # A coffee store's queue numbers for its customers: no login, a layout of its
  # own without the app's bar, and no on_mount, since who is signed in plays no part.
  scope "/q", ZahlungsWeb do
    pipe_through [:browser]

    live_session :queue_screen, layout: false, root_layout: {ZahlungsWeb.Layouts, :screen} do
      live "/:token", QueueScreenLive, :index
    end
  end

  scope "/", ZahlungsWeb do
    pipe_through [:browser]

    delete "/users/log_out", UserSessionController, :delete
    get "/users/confirm", UserConfirmationController, :new
    post "/users/confirm", UserConfirmationController, :create
    get "/users/confirm/:token", UserConfirmationController, :edit
    post "/users/confirm/:token", UserConfirmationController, :update
  end
end
