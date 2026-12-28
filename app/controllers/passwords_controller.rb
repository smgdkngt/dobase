class PasswordsController < ApplicationController
  allow_unauthenticated_access
  before_action :set_user_by_token, only: %i[ edit update ]
  rate_limit to: 10, within: 3.minutes, only: :create, with: -> { redirect_to new_password_path, alert: _("Try again later.") }

  def new
  end

  def create
    if user = User.active.find_by(email_address: params[:email_address])
      PasswordsMailer.reset(user).deliver_later
    end

    redirect_to new_session_path, notice: _("If there's an account for that email address, we've sent a reset link.")
  end

  def edit
  end

  def update
    # An empty password is no new one: has_secure_password skips "" and refuses nil
    if @user.update(password: params[:password].presence, password_confirmation: params[:password_confirmation])
      @user.sessions.destroy_all
      SecurityMailer.password_changed(@user).deliver_later unless Demo.enabled?
      if @user.otp_required?
        session[:two_factor_token] = @user.generate_token_for(:two_factor_challenge)
        redirect_to new_two_factor_challenge_path, notice: _("Password has been reset. Enter your verification code to sign in.")
      else
        start_new_session_for @user
        redirect_to root_path, notice: _("Password has been reset.")
      end
    else
      redirect_to edit_password_path(params[:token]), alert: @user.errors.full_messages.to_sentence
    end
  end

  private
    def set_user_by_token
      @user = User.find_by_password_reset_token!(params[:token])
      if @user.deactivated?
        redirect_to new_session_path, alert: _("This account has been deactivated.")
      end
    rescue ActiveSupport::MessageVerifier::InvalidSignature
      redirect_to new_password_path, alert: _("Password reset link is invalid or has expired.")
    end
end
