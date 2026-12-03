# frozen_string_literal: true

class InvitationAnsweredNotifier < Noticed::Event
  required_params :tool, :answer, :email

  deliver_by :custom_action_cable,
    class: "Noticed::DeliveryMethods::CustomActionCable",
    stream: -> { "notifications:#{recipient.id}" },
    message: -> { I18n.with_locale(Translation.supported(recipient.try(:locale)) || I18n.default_locale) { notification_data } }

  notification_methods do
    def message
      who = event.params[:respondent]&.name || event.params[:email] || _("Someone")
      count = event.params[:count].to_i
      if count > 1
        if event.params[:answer] == "accepted"
          n_("%{person} accepted your invitation to %{count} tool", "%{person} accepted your invitations to %{count} tools", count, person: who)
        else
          n_("%{person} declined your invitation to %{count} tool", "%{person} declined your invitations to %{count} tools", count, person: who)
        end
      else
        tool_name = event.params[:tool]&.name || _("a tool")
        if event.params[:answer] == "accepted"
          _("%{person} accepted your invitation to %{tool}", person: who, tool: tool_name)
        else
          _("%{person} declined your invitation to %{tool}", person: who, tool: tool_name)
        end
      end
    end

    def url
      tool = event.params[:tool]
      tool ? edit_tool_path(tool, tab: "collaborators") : root_path
    end

    def icon_name
      "users"
    end

    def notification_data
      {
        id: id,
        type: "InvitationAnsweredNotifier",
        tool_id: event.params[:tool]&.id,
        message: message,
        url: url,
        icon: icon_name,
        read_at: read_at,
        created_at: created_at.iso8601
      }
    end
  end
end
