class SessionsController < ApplicationController
  allow_unauthenticated_access only: %i[ new create ]
  rate_limit to: 10, within: 3.minutes, only: :create, with: -> { redirect_to new_session_path, alert: _("Try again later.") }

  def new
    if authenticated?
      redirect_to root_path
    elsif User.none?
      # A new installation: nobody to sign in as yet, so the first account it is
      redirect_to signup_path
    else
      @pending_invitations = pending_invitations_from_return_to
    end
  end

  def create
    if user = User.authenticate_by(params.permit(:email_address, :password))
      if user.deactivated?
        session.delete(:return_to_after_authenticating)
        redirect_to new_session_path, alert: _("This account has been deactivated.")
      elsif user.otp_required?
        session[:two_factor_token] = user.generate_token_for(:two_factor_challenge)
        redirect_to new_two_factor_challenge_path
      else
        start_new_session_for user
        redirect_to after_authentication_url
      end
    else
      redirect_to new_session_path(email_address: params[:email_address].presence), alert: _("Try another email address or password.")
    end
  end

  def destroy
    if params[:id]
      # Revoke a specific other session
      session_to_revoke = current_user.sessions.find(params[:id])
      session_to_revoke.destroy
      redirect_to edit_profile_path(tab: "sessions"), notice: _("Session revoked."), status: :see_other
    else
      # Log out current session
      terminate_session
      redirect_to new_session_path, status: :see_other
    end
  end

  private

  def pending_invitations_from_return_to
    return [] if session[:return_to_after_authenticating].blank?

    path = URI.parse(session[:return_to_after_authenticating]).path
    match = path.match(%r{\A/invitations/([^/]+)/accept\z})
    return [] unless match

    invitation = Invitation.includes(:invited_by, tool: :tool_type).find_by(token: match[1])
    return [] unless invitation&.acceptable?

    others = Invitation.active
      .where(email: invitation.email)
      .where.not(id: invitation.id)
      .includes(:invited_by, tool: :tool_type)
      .order(:created_at)
      .to_a
    [ invitation, *others ]
  rescue URI::InvalidURIError
    []
  end
end
