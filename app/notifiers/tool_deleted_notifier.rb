# frozen_string_literal: true

class ToolDeletedNotifier < Noticed::Event
  required_params :tool_name

  deliver_by :custom_action_cable,
    class: "Noticed::DeliveryMethods::CustomActionCable",
    stream: -> { "notifications:#{recipient.id}" },
    message: -> { I18n.with_locale(Translation.supported(recipient.try(:locale)) || I18n.default_locale) { notification_data } }

  notification_methods do
    def message
      actor = event.params[:deleted_by]
      _("%{person} deleted %{tool}", person: actor&.name || event.params[:deleted_by_name] || _("Someone"), tool: event.params[:tool_name] || _("a tool"))
    end

    def url
      tools_path
    end

    def icon_name
      "trash-2"
    end

    def notification_data
      {
        id: id,
        type: "ToolDeletedNotifier",
        tool_id: nil,
        message: message,
        url: url,
        icon: icon_name,
        read_at: read_at,
        created_at: created_at.iso8601
      }
    end
  end
end
