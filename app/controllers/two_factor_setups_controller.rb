# frozen_string_literal: true

class TwoFactorSetupsController < ApplicationController
  include CurrentPasswordLimited

  limit_password_attempts only: %i[create destroy], with: :refuse_more_attempts
  before_action :refuse_another, only: %i[new create]

  def new
    secret = ROTP::Base32.random
    session[:pending_otp_secret] = secret

    @otp_secret = secret
    @qr_svg = generate_qr_svg(secret)
  end

  def create
    secret = session[:pending_otp_secret]
    unless secret
      redirect_to edit_profile_path(tab: "security"), alert: _("Setup expired. Please try again.")
      return
    end

    return refuse_setup(secret, _("Incorrect password.")) unless current_user.authenticate(params[:password].to_s)

    totp = ROTP::TOTP.new(secret, issuer: Rails.application.config.x.app.name)
    if used_at = totp.verify(params[:code].to_s.strip, drift_behind: 15, drift_ahead: 15)
      # In one go, and only once: two submits at the same time would each hand out codes
      @recovery_codes = current_user.with_lock do
        next if current_user.otp_required?

        current_user.update!(otp_secret: secret, otp_required: true, otp_last_used_at: used_at)
        current_user.generate_recovery_codes
      end
      return refuse_another unless @recovery_codes

      session.delete(:pending_otp_secret)
      SecurityMailer.two_factor_changed(current_user, true).deliver_later unless Demo.enabled?
    else
      refuse_setup(secret, _("Invalid code. Please try again."))
    end
  end

  def destroy
    return refuse_on_security_tab(_("Incorrect password.")) unless current_user.authenticate(params[:password].to_s)

    current_user.reset_two_factor!
    SecurityMailer.two_factor_changed(current_user, false).deliver_later unless Demo.enabled?
    redirect_to edit_profile_path(tab: "security")
  end

  private

  # Someone who has it switches it off first, which asks for the password: setting it up
  # again would put another phone in the place of theirs without it
  def refuse_another
    redirect_to edit_profile_path(tab: "security") if current_user.otp_required?
  end

  # The same key again, which is in their app by now
  def refuse_setup(secret, alert)
    @otp_secret = secret
    @qr_svg = generate_qr_svg(secret)
    flash.now[:alert] = alert
    render :new, status: :unprocessable_entity
  end

  def generate_qr_svg(secret)
    totp = ROTP::TOTP.new(secret, issuer: Rails.application.config.x.app.name)
    uri = totp.provisioning_uri(current_user.email_address)
    qr = RQRCode::QRCode.new(uri)
    qr.as_svg(
      module_size: 4,
      standalone: true,
      use_path: true,
      viewbox: true,
      svg_attributes: { class: "w-48 h-48 mx-auto" }
    )
  end
end
