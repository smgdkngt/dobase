# frozen_string_literal: true

class NotificationChannel < ApplicationCable::Channel
  periodically :touch_presence, every: 30.seconds

  def subscribed
    @present = true
    NotificationPresence.connect(current_user.id)
    stream_from "notifications:#{current_user.id}"
  end

  def unsubscribed
    return unless @present

    @present = false
    NotificationPresence.disconnect(current_user.id)
  end

  private

  def touch_presence
    NotificationPresence.touch(current_user.id) if @present
  end
end
