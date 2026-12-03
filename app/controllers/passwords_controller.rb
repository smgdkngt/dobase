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

    redirect_to new_session_path, notice: _("Password reset instructions sent (if user with that email address exists).")
  end

  def edit
  end

  def update
    if @user.update(params.permit(:password, :password_confirmation))
      @user.sessions.destroy_all
      SecurityMailer.password_changed(@user).deliver_later unless Demo.enabled?
      redirect_to new_session_path, notice: _("Password has been reset.")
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
