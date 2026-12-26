defmodule Release do
  @moduledoc """
  Responsible for custom release commands
  """

  alias Zahlungs.Accounts
  alias Zahlungs.Accounts.Mfa
  alias Zahlungs.Uploads
  alias Zahlungs.Uploads.Transfer
  alias ZahlungsWeb.UserAuth

  @app :zahlungs

  def migrate do
    for repo <- repos() do
      {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :up, all: true))
    end
  end

  def rollback(repo, version) do
    {:ok, _, _} = Ecto.Migrator.with_repo(repo, &Ecto.Migrator.run(&1, :down, to: version))
  end

  @doc """
  Runs priv/repo/seeds.exs inside a release:

      bin/zahlungs eval "Release.seed"

  In prod the seeds only create accounts when SEED_ADMIN_EMAIL /
  SEED_ADMIN_PASSWORD (and optionally SEED_CASHIER_*) are set, and they never
  insert the sample catalog.
  """
  def seed do
    for repo <- repos() do
      {:ok, _, _} =
        Ecto.Migrator.with_repo(repo, fn _repo ->
          seeds = Application.app_dir(@app, "priv/repo/seeds.exs")
          Code.eval_file(seeds)
        end)
    end
  end

  @doc """
  Does the S3 bucket in the environment work, and is it private? Writes, reads
  and deletes one small file:

      bin/zahlungs eval "Release.check_uploads"
  """
  def check_uploads do
    start_http()
    {status, lines} = Transfer.check()
    Enum.each(lines, &IO.puts/1)
    finish(status)
  end

  @doc """
  Copies the uploaded files on disk (`UPLOADS_DIR`) to the S3 bucket. Safe to
  run again, and while the app runs; deletes nothing on disk:

      bin/zahlungs eval "Release.copy_uploads"
  """
  def copy_uploads do
    start_http()

    case Transfer.copy() do
      {status, %{} = counts} ->
        IO.puts("Dari folder #{Uploads.dir()}")

        for {folder, name} <- [{"products", "Foto produk"}, {"topup_proofs", "Bukti transfer"}] do
          count = counts[folder]

          IO.puts(
            "#{name}: #{count.copied} disalin, #{count.skipped} sudah ada, #{count.failed} gagal"
          )
        end

        finish(status)

      {:error, lines} ->
        Enum.each(lines, &IO.puts/1)
        finish(:error)
    end
  end

  @doc """
  Turns two-step login off for someone who lost both their phone and their
  recovery codes, and signs them out everywhere; the password stays. Call them
  back on the number already on file first (`docs/DEPLOYMENT.md`). Through `rpc`,
  not `eval`: the running app has to close their open pages.

      bin/zahlungs rpc 'Release.disable_mfa("pemilik@contoh.test")'
  """
  def disable_mfa(email) when is_binary(email) do
    with %{} = user <- Accounts.get_user_by_email(String.trim(email)),
         {:ok, user} <-
           UserAuth.closing_pages(user, fn -> Mfa.disable(user, end_sessions: true) end) do
      IO.puts("Verifikasi dua langkah dimatikan untuk #{user.email}.")
      :ok
    else
      nil ->
        IO.puts("Tidak ada akun dengan email itu.")
        :error

      {:error, :not_enabled} ->
        IO.puts("Verifikasi dua langkah memang tidak aktif.")
        :error
    end
  end

  # `eval` doesn't start the app.
  defp start_http do
    Application.load(@app)
    {:ok, _} = Application.ensure_all_started(:ssl)
  end

  # Exit status 1 for `eval`; not System.halt/1, which through `rpc` would
  # stop the running server.
  defp finish(:ok), do: :ok
  defp finish(:error), do: exit({:shutdown, 1})

  defp repos do
    Application.load(@app)
    Application.fetch_env!(@app, :ecto_repos)
  end
end
