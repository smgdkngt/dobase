# frozen_string_literal: true

class InvitationAcceptancesController < ApplicationController
  allow_unauthenticated_access only: [ :show, :create, :destroy ]

  before_action :set_invitation

  def show
    if authenticated?
      if @invitation.is_a?(AccountInvitation) && @invitation.for?(current_user)
        redirect_to root_path, notice: _("You already have an account.")
        return
      end

      @tool = @invitation.tool if @invitation.respond_to?(:tool)
      @inviter = @invitation.invited_by
      # A link can be in anyone's hands: what else its address is invited to is for that address
      @invitations = @tool && @invitation.for?(current_user) ? open_invitations_for(@invitation) : [ @invitation ]
    else
      redirect_to_authentication
    end
  end

  def create
    if !authenticated?
      redirect_to_authentication
    elsif @invitation.is_a?(AccountInvitation)
      if @invitation.for?(current_user)
        @invitation.accept!
        redirect_to root_path, notice: _("You already have an account.")
      else
        redirect_to invitation_acceptance_path(token: @invitation.token),
                    alert: _("This invitation is for %{email}. Sign in with that address to accept it.", email: @invitation.email)
      end
    elsif @invitation.for?(current_user)
      current_user.confirm_address!(@invitation.email)
      if params[:all].present?
        accepted = Invitation.accept_all!(open_invitations_for(@invitation), current_user)
        redirect_to tool_path(@invitation.tool),
                    notice: n_("You are now a collaborator on %{count} tool!", "You are now a collaborator on %{count} tools!", accepted.size)
      else
        @invitation.accept!(current_user)
        remaining = next_open_invitation_for(current_user)
        target = remaining ? invitation_acceptance_path(token: remaining.token) : tool_path(@invitation.tool)
        redirect_to target, notice: _("You are now a collaborator on %{name}!", name: @invitation.tool.name)
      end
    else
      redirect_to invitation_acceptance_path(token: @invitation.token),
                  alert: _("This invitation is for %{email}. Sign in with that address to accept it.", email: @invitation.email)
    end
  end

  def destroy
    if @invitation.is_a?(AccountInvitation)
      @invitation.decline!
      redirect_to root_path, notice: _("Invitation declined.")
      return
    end

    respondent = current_user if authenticated? && @invitation.for?(current_user)
    if params[:all].present? && respondent
      declined = Invitation.decline_all!(open_invitations_for(@invitation), respondent: respondent)
      redirect_to root_path, notice: n_("%{count} invitation declined.", "%{count} invitations declined.", declined.size)
    else
      @invitation.decline!(respondent: respondent)
      remaining = respondent ? next_open_invitation_for(respondent) : nil
      target = remaining ? invitation_acceptance_path(token: remaining.token) : root_path
      redirect_to target, notice: _("Invitation declined.")
    end
  end

  private

  def open_invitations_for(invitation)
    others = Invitation.active
      .where(email: invitation.email)
      .where.not(id: invitation.id)
      .includes(:invited_by, tool: :tool_type)
      .order(:created_at)
      .to_a
    [ invitation, *others ]
  end

  def next_open_invitation_for(user)
    Invitation.active.where(email: user.email_address).order(:created_at).first
  end

  def set_invitation
    @invitation = Invitation.find_by(token: params[:token]) || AccountInvitation.find_by!(token: params[:token])

    unless @invitation.acceptable?
      message = @invitation.expired? ? _("This invitation has expired.") : _("This invitation is no longer valid.")
      redirect_to root_path, alert: message
    end
  rescue ActiveRecord::RecordNotFound
    redirect_to root_path, alert: _("Invalid invitation link.")
  end

  def redirect_to_authentication
    existing_user = User.find_by(email_address: @invitation.email)

    if existing_user
      if @invitation.is_a?(AccountInvitation)
        redirect_to new_session_path, notice: _("You already have an account. Please sign in.")
      else
        session[:return_to_after_authenticating] = invitation_acceptance_url(token: @invitation.token)
        redirect_to new_session_path, notice: _("Please sign in to accept the invitation.")
      end
    else
      session[:pending_invitation_token] = @invitation.token
      redirect_to signup_path, notice: _("Create an account to accept the invitation.")
    end
  end
end
