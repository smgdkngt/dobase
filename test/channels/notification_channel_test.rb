# frozen_string_literal: true

require "test_helper"

class NotificationChannelTest < ActionCable::Channel::TestCase
  setup { @user = users(:one) }
  teardown { NotificationPresence.reset! }

  test "subscribing streams user notifications and tracks live presence" do
    stub_connection current_user: @user

    subscribe
    assert subscription.confirmed?
    assert_has_stream "notifications:#{@user.id}"
    assert NotificationPresence.online?(@user.id)

    unsubscribe
    assert_not NotificationPresence.online?(@user.id)
  end

  test "rejected token connection does not mark user online" do
    token = @user.access_tokens.create!(name: "CLI")
    stub_connection current_user: @user, access_token: token

    subscribe
    assert subscription.rejected?
    assert_not NotificationPresence.online?(@user.id)
  end
end
