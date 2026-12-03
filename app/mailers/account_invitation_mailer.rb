# frozen_string_literal: true

class AccountInvitationMailer < ApplicationMailer
  def invitation(invitation)
    @invitation = invitation
    @inviter = invitation.invited_by
    @accept_url = invitation_acceptance_url(token: invitation.token)

    in_language_of(nil, fallback: @inviter) do
      mail(
        to: invitation.email,
        subject: _("%{person} invited you to join %{app_name}", person: @inviter.name, app_name: Rails.application.config.x.app.name)
      )
    end
  end
end
