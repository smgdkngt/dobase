# frozen_string_literal: true

module WebPushTestHelper
  def with_vapid_keys(keys = nil, subject: "mailto:admin@example.com")
    keys ||= begin
      generated = WebPush.generate_key
      {
        public_key: generated.public_key_for_push_header,
        private_key: generated.private_key.delete("=")
      }
    end

    config = Rails.application.config.x.web_push
    previous = [ config.public_key, config.private_key, config.subject ]
    config.public_key = keys[:public_key]
    config.private_key = keys[:private_key]
    config.subject = subject
    yield keys
  ensure
    config.public_key, config.private_key, config.subject = previous
    NotificationPresence.reset!
    PushNotifications.reset_rate_limits!
  end

  def sample_push_subscription_params(endpoint: "https://fcm.googleapis.com/fcm/send/#{SecureRandom.hex(8)}")
    {
      endpoint: endpoint,
      p256dh: WebPush.generate_key.public_key_for_push_header,
      auth: Base64.urlsafe_encode64(SecureRandom.random_bytes(16), padding: false)
    }
  end
end
