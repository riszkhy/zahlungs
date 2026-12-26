defmodule ZahlungsWeb.TwoFactorHTML do
  @moduledoc "The pages of `ZahlungsWeb.TwoFactorController` and their section on a profile."
  use ZahlungsWeb, :html

  alias Zahlungs.Accounts.Mfa
  alias Zahlungs.LocalTime

  embed_templates "two_factor_html/*"

  # So few recovery codes left that it is time for new ones.
  @few 3

  def address(user, page \\ "")
  def address(%{role: "superadmin"}, page), do: "/platform/two_factor" <> page
  def address(_user, page), do: "/users/two_factor" <> page

  def profile_path(%{role: "superadmin"}), do: ~p"/platform/profile"
  def profile_path(_user), do: ~p"/users/settings"

  @doc "Unused recovery codes, or nil when two-step login is off."
  def codes_left(user), do: if(Mfa.enabled?(user), do: Mfa.recovery_codes_left(user))

  attr :user, :map, required: true
  attr :left, :integer, required: true, doc: "`codes_left/1`"

  @doc "Two-step login on the user's profile; nothing for someone who isn't offered it."
  def section(assigns) do
    ~H"""
    <section :if={Mfa.offered?(@user) or Mfa.enabled?(@user)} id="two-factor" class="space-y-3">
      <h2 class="text-title-md">Verifikasi dua langkah</h2>
      <.status user={@user} left={@left} />
      <.md_button variant="tonal" href={address(@user)}>
        {if Mfa.enabled?(@user), do: "Atur", else: "Nyalakan"}
      </.md_button>
    </section>
    """
  end

  attr :user, :map, required: true
  attr :left, :integer, required: true

  def status(assigns) do
    assigns = assign(assigns, :few?, is_integer(assigns.left) and assigns.left <= @few)

    ~H"""
    <p :if={!Mfa.enabled?(@user)} class="text-body-md text-on-surface-variant">
      Belum aktif. Setelah dinyalakan, login meminta password dan kode dari HP Anda.
    </p>
    <div :if={Mfa.enabled?(@user)} class="space-y-1 text-body-md">
      <p>
        <.md_badge tone="success">Aktif</.md_badge>
        sejak {@user.mfa_enabled_at |> LocalTime.to_local() |> Calendar.strftime("%d/%m/%Y")}
      </p>
      <p :if={@few?} class="text-error">Sisa {@left} kode cadangan. Buat yang baru.</p>
      <p :if={!@few?} class="text-on-surface-variant">Sisa {@left} kode cadangan.</p>
    </div>
    """
  end

  attr :id, :string, required: true

  def password(assigns) do
    ~H"""
    <.md_text_field
      id={@id}
      type="password"
      name="current_password"
      value=""
      label="Password Anda"
      autocomplete="current-password"
      required
    />
    """
  end

  attr :id, :string, required: true

  def any_code(assigns) do
    ~H"""
    <.md_text_field
      id={@id}
      name="totp"
      value=""
      label="Kode 6 angka atau kode cadangan"
      autocomplete="one-time-code"
      maxlength="20"
      required
    />
    """
  end

  defp qr(user, secret) do
    "Zahlungs:#{user.email}"
    |> NimbleTOTP.otpauth_uri(secret, issuer: "Zahlungs")
    |> ZahlungsWeb.TableQr.qr()
    |> raw()
  end

  # In fours, to type it over.
  defp readable(secret) do
    secret
    |> Base.encode32(padding: false)
    |> String.graphemes()
    |> Enum.chunk_every(4)
    |> Enum.map_join(" ", &Enum.join/1)
  end
end
