# frozen_string_literal: true

class RegistrationsController < ApplicationController
  allow_unauthenticated_access
  rate_limit to: 10, within: 3.minutes, only: :create, with: -> { redirect_to signup_path, alert: _("Too many attempts. Try again later.") }

  def new
    return redirect_to root_path if authenticated?

    unless registration_allowed?
      redirect_to login_path, alert: _("Registration is by invitation only.")
      return
    end
    @user = User.new(email_address: pending_invitation&.email)
    @first_user = User.none?
  end

  def create
    unless registration_allowed?
      redirect_to login_path, alert: _("Registration is by invitation only.")
      return
    end

    @first_user = User.none?

    unless @first_user || verify_altcha
      @user = User.new(user_params)
      flash.now[:alert] = _("Please complete the verification.")
      return render :new, status: :unprocessable_entity
    end

    @user = User.new(user_params)
    # An invitation is for its address, so signing up through one uses that address
    if pending_invitation
      @user.email_address = pending_invitation.email
      @user.email_confirmed_at = Time.current
    end
    # The zone the browser is in (time_zone_controller.js), so times are right from the start
    @user.timezone = User.time_zone_for(params[:time_zone]) || @user.timezone

    saved = User.transaction do
      @user.assign_attributes(admin: true, email_confirmed_at: Time.current) if User.none?
      @user.save
    end

    if saved
      start_new_session_for(@user)

      if (redirect_path = accept_pending_invitation(@user))
        redirect_to redirect_path, notice: _("Welcome to %{app_name}! You've been added as a collaborator.", app_name: helpers.app_name)
      else
        redirect_to root_path
      end
    else
      render :new, status: :unprocessable_entity
    end
  end

  private

  def registration_allowed?
    # Visitors of the demo try it without an account
    return false if Demo.enabled?
    # Open registration when no users exist (first user setup)
    return true if User.none?
    # Allow registration via a valid invitation link
    return true if pending_invitation
    # Otherwise closed unless explicitly enabled
    Installation.open_registration?
  end

  def verify_altcha
    payload = params[:altcha]
    return false if payload.blank?

    parsed = JSON.parse(Base64.decode64(payload), symbolize_names: true)
    Altcha::V1.verify_solution(parsed, altcha_hmac_key)
  rescue JSON::ParserError, ArgumentError
    false
  end

  def altcha_hmac_key
    Rails.application.secret_key_base.first(32)
  end

  def user_params
    params.require(:user).permit(:first_name, :last_name, :email_address, :password, :password_confirmation)
  end

  def pending_invitation
    return @pending_invitation if defined?(@pending_invitation)

    if session[:pending_invitation_token].present?
      token = session[:pending_invitation_token]
      invitation = Invitation.includes(:invited_by, tool: :tool_type).find_by(token: token) || AccountInvitation.find_by(token: token)
      @pending_invitation = invitation if invitation&.acceptable?
    end
  end
  helper_method :pending_invitation

  def pending_invitations
    return @pending_invitations if defined?(@pending_invitations)

    @pending_invitations = if pending_invitation
      others = Invitation.active
        .where(email: pending_invitation.email)
        .includes(:invited_by, tool: :tool_type)
        .order(:created_at)
      if pending_invitation.is_a?(Invitation)
        [ pending_invitation, *others.where.not(id: pending_invitation.id) ]
      else
        others.to_a
      end
    else
      []
    end
  end
  helper_method :pending_invitations

  def accept_pending_invitation(user)
    invitation = pending_invitation
    invitations = pending_invitations
    session.delete(:pending_invitation_token)
    return unless invitation&.for?(user)

    if invitation.is_a?(AccountInvitation)
      invitation.accept!
      accepted = Invitation.accept_all!(invitations, user)
      tool_path(accepted.first.tool) if accepted.any?
    else
      Invitation.accept_all!(invitations, user)
      tool_path(invitation.tool)
    end
  end
end
