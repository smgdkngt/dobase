# frozen_string_literal: true

Rails.application.config.x.web_push = ActiveSupport::OrderedOptions.new
Rails.application.config.x.web_push.public_key = ENV["VAPID_PUBLIC_KEY"].presence
Rails.application.config.x.web_push.private_key = ENV["VAPID_PRIVATE_KEY"].presence
Rails.application.config.x.web_push.subject = ENV["VAPID_SUBJECT"].presence

Rails.application.config.after_initialize do
  PushNotifications.warn_if_misconfigured
end
