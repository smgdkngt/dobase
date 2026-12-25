# frozen_string_literal: true

class TwoFactorChallengesController < ApplicationController
  allow_unauthenticated_access
  rate_limit to: 10, within: 3.minutes, only: :create, with: :refuse_more_attempts

  before_action :ensure_otp_user

  # And per account, wherever the attempts come from: after ensure_otp_user, which finds it
  rate_limit to: 10, within: 15.minutes, name: "account", by: -> { @user.id }, only: :create, with: :refuse_more_attempts

  def new
  end

  def create
    code = params[:code].to_s.strip

    if @user.verify_otp(code) || @user.verify_recovery_code(code)
      session.delete(:two_factor_token)
      start_new_session_for @user
      redirect_to after_authentication_url
    else
      @recovery_mode = params[:mode] == "recovery"
      flash.now[:alert] = _("Invalid code. Please try again.")
      render :new, status: :unprocessable_entity
    end
  end

  private

  def refuse_more_attempts
    redirect_to new_two_factor_challenge_path, alert: _("Too many attempts. Try again later.")
  end

  def ensure_otp_user
    @user = User.find_by_token_for(:two_factor_challenge, session[:two_factor_token].to_s)

    unless @user&.active? && @user.otp_required?
      session.delete(:two_factor_token)
      redirect_to new_session_path
    end
  end
end
