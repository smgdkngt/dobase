# frozen_string_literal: true

module People
  class InvitationsController < ApplicationController
    include AdminAuthorization

    def create
      email = params[:email].to_s.strip.downcase

      if User.exists?(email_address: email)
        return redirect_to people_path, alert: _("%{email} already has an account.", email: email)
      end

      if AccountInvitation.active.exists?(email: email)
        return redirect_to people_path, alert: _("Invitation already pending.")
      end

      AccountInvitation.where(email: email).destroy_all
      invitation = AccountInvitation.new(email: email, invited_by: current_user)

      if invitation.save
        AccountInvitationMailer.invitation(invitation).deliver_later
        redirect_to people_path, notice: _("Invitation sent to %{email}.", email: email)
      else
        redirect_to people_path, alert: invitation.errors.full_messages.first
      end
    end

    def update
      invitation = AccountInvitation.where.not(status: "accepted").find(params[:id])

      if invitation.update(status: "pending", expires_at: 7.days.from_now)
        AccountInvitationMailer.invitation(invitation).deliver_later
        redirect_to people_path, notice: _("Invitation resent.")
      else
        redirect_to people_path, alert: invitation.errors.full_messages.first
      end
    end

    def destroy
      invitation = AccountInvitation.pending.find(params[:id])
      invitation.destroy!
      redirect_to people_path, notice: _("Invitation cancelled.")
    end
  end
end
