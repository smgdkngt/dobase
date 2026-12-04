# frozen_string_literal: true

require "test_helper"

class NotificationPresenceTest < ActiveSupport::TestCase
  teardown { NotificationPresence.reset! }

  test "tracks multiple tabs and goes offline only after the last disconnects" do
    user_id = users(:one).id
    assert_not NotificationPresence.online?(user_id)

    NotificationPresence.connect(user_id)
    assert NotificationPresence.online?(user_id)

    NotificationPresence.connect(user_id)
    NotificationPresence.disconnect(user_id)
    assert NotificationPresence.online?(user_id)

    NotificationPresence.disconnect(user_id)
    assert_not NotificationPresence.online?(user_id)
  end
end
