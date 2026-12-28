# frozen_string_literal: true

class ToolInvitationNotifier < Noticed::Event
  required_params :invitation, :tool, :invited_by, :recipient_user

  # Email is sent directly by CollaboratorsController, so only ActionCable here
  deliver_by :custom_action_cable,
    class: "Noticed::DeliveryMethods::CustomActionCable",
    stream: -> { "notifications:#{recipient.id}" },
    message: -> { I18n.with_locale(Translation.supported(recipient.try(:locale)) || I18n.default_locale) { notification_data } }

  notification_methods do
    def message
      inviter = event.params[:invited_by]
      active = active_invitations
      if active.size > 1
        n_("%{person} invited you to collaborate on %{count} tool", "%{person} invited you to collaborate on %{count} tools",
          active.size, person: inviter&.name || _("Someone"))
      else
        tool = active.first&.tool || event.params[:tool]
        _("%{person} invited you to collaborate on %{tool}", person: inviter&.name || _("Someone"), tool: tool&.name || _("a tool"))
      end
    end

    # The link says the address is theirs, so in the app it's only for whom that is known of
    def url
      return root_path unless recipient.address_known?

      invitation = active_invitations.first || event.params[:invitation]
      invitation ? invitation_acceptance_path(token: invitation.token) : root_path
    end

    def icon_name
      "users"
    end

    def notification_data
      {
        id: id,
        type: "ToolInvitationNotifier",
        tool_id: event.params[:tool]&.id,
        message: message,
        url: url,
        icon: icon_name,
        read_at: read_at,
        created_at: created_at.iso8601
      }
    end

    private

    def active_invitations
      return [] unless recipient.address_known?

      tool_ids = Array(event.params[:tool_ids]).map(&:to_i)
      if tool_ids.any? && recipient.respond_to?(:email_address)
        Invitation.active.where(email: recipient.email_address, tool_id: tool_ids).includes(:tool).order(:created_at).to_a
      else
        invitation = event.params[:invitation]
        invitation&.acceptable? ? [ invitation ] : []
      end
    end
  end
end
