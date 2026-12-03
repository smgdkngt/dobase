# frozen_string_literal: true

class CollaboratorMailer < ApplicationMailer
  def invitation(invitation)
    @invitation = invitation
    @tool = invitation.tool
    @inviter = invitation.invited_by
    @accept_url = invitation_acceptance_url(token: invitation.token)

    in_language_of(User.find_by(email_address: invitation.email), fallback: @inviter) do
      mail(
        to: invitation.email,
        subject: _("%{person} invited you to collaborate on %{tool}", person: @inviter.name, tool: @tool.name)
      )
    end
  end

  def invitations(invitation_ids)
    @invitations = Invitation.active.where(id: invitation_ids).includes(:invited_by, tool: :tool_type).order(:id).to_a
    return if @invitations.empty?

    if @invitations.one?
      @invitation = @invitations.first
      @tool = @invitation.tool
      @inviter = @invitation.invited_by
      @accept_url = invitation_acceptance_url(token: @invitation.token)

      in_language_of(User.find_by(email_address: @invitation.email), fallback: @inviter) do
        mail(
          to: @invitation.email,
          subject: _("%{person} invited you to collaborate on %{tool}", person: @inviter.name, tool: @tool.name),
          template_name: "invitation"
        )
      end
      return
    end

    @inviter = @invitations.first.invited_by
    @accept_url = invitation_acceptance_url(token: @invitations.first.token)

    in_language_of(User.find_by(email_address: @invitations.first.email), fallback: @inviter) do
      mail(
        to: @invitations.first.email,
        subject: n_("%{person} invited you to collaborate on %{count} tool", "%{person} invited you to collaborate on %{count} tools",
          @invitations.size, person: @inviter.name)
      )
    end
  end
end
