# frozen_string_literal: true

module Noticed
  module DeliveryMethods
    class WebPush < DeliveryMethod
      MAX_BODY_LENGTH = 1000

      def deliver
        return unless PushNotifications.deliverable_to?(recipient)
        return if notification.read?

        message = payload
        recipient.push_subscriptions.find_each do |subscription|
          deliver_to(subscription, message)
        end
      end

      private

      def payload
        I18n.with_locale(::Translation.supported(recipient.try(:locale)) || I18n.default_locale) do
          JSON.generate(
            title: Rails.application.config.x.app.name,
            options: {
              body: notification.message.to_s.truncate(MAX_BODY_LENGTH),
              icon: "/icon-192.png",
              badge: "/icon-192.png",
              tag: "notification-#{notification.id}",
              data: {
                path: notification.url
              }
            }
          )
        end
      end

      def deliver_to(subscription, message)
        return if PushNotifications.rate_limited?(subscription.id)

        PushNotifications.payload_send(
          endpoint: subscription.endpoint,
          p256dh: subscription.p256dh,
          auth: subscription.auth,
          message: message
        )
        subscription.update_column(:last_used_at, Time.current)
      rescue ::WebPush::ExpiredSubscription, ::WebPush::InvalidSubscription
        subscription.destroy
      rescue ::WebPush::TooManyRequests => error
        retry_after = PushNotifications.parse_retry_after(error.response&.[]("Retry-After"))
        PushNotifications.record_rate_limit(subscription.id, retry_after)
        Rails.logger.warn("WebPush rate limited for subscription #{subscription.id} (retry_after=#{retry_after.inspect})")
      rescue ::WebPush::Unauthorized, ::WebPush::PayloadTooLarge, ::WebPush::ResponseError => error
        Rails.logger.warn("WebPush delivery failed for subscription #{subscription.id} (#{error.class}, status=#{error.response&.code}): #{error.message.lines.first&.strip}")
      rescue StandardError => error
        Rails.logger.warn("WebPush delivery failed for subscription #{subscription.id} (#{error.class}): #{error.message}")
      end
    end
  end
end
