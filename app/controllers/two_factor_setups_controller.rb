# frozen_string_literal: true

class TwoFactorSetupsController < ApplicationController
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

    totp = ROTP::TOTP.new(secret, issuer: Rails.application.config.x.app.name)
    if totp.verify(params[:code].to_s.strip, drift_behind: 15, drift_ahead: 15)
      current_user.update!(otp_secret: secret, otp_required: true)
      @recovery_codes = current_user.generate_recovery_codes
      session.delete(:pending_otp_secret)
      SecurityMailer.two_factor_changed(current_user, true).deliver_later unless Demo.enabled?
    else
      @otp_secret = secret
      @qr_svg = generate_qr_svg(secret)
      flash.now[:alert] = _("Invalid code. Please try again.")
      render :new, status: :unprocessable_entity
    end
  end

  def destroy
    unless current_user.authenticate(params[:password].to_s)
      # This form submits scoped to the "profile-form" turbo-frame, so a
      # redirect would be chased as a frame request: the flash would be read
      # (and swept) rendering that response, but discarded on the client since
      # the toast lives outside the frame — it would never actually be seen.
      # Render inline instead, like a normal failed-form response.
      @user = current_user
      @sessions = current_user.sessions.ordered
      @access_tokens = current_user.access_tokens.newest_first
      @open_tab = "security"
      flash.now[:alert] = _("Incorrect password.")
      render "profiles/edit", status: :unprocessable_entity
      return
    end

    current_user.reset_two_factor!
    SecurityMailer.two_factor_changed(current_user, false).deliver_later unless Demo.enabled?
    redirect_to edit_profile_path(tab: "security")
  end

  private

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
