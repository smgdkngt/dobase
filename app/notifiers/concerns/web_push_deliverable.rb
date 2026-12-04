# frozen_string_literal: true

module WebPushDeliverable
  extend ActiveSupport::Concern

  included do
    deliver_by :web_push,
      class: "Noticed::DeliveryMethods::WebPush",
      before_enqueue: -> { throw :abort unless PushNotifications.deliverable_to?(recipient) },
      if: -> { PushNotifications.deliverable_to?(recipient) && !read? }
  end
end
