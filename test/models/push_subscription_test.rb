# frozen_string_literal: true

require "test_helper"

class PushSubscriptionTest < ActiveSupport::TestCase
  include WebPushTestHelper

  test "creates a valid subscription bound to a session and rejects bad endpoints or keys" do
    session = users(:one).sessions.create!
    params = sample_push_subscription_params
    sub = PushSubscription.subscribe!(user: users(:one), session: session, **params, user_agent: "Mozilla/5.0 Chrome/135.0")

    assert_predicate sub, :persisted?
    assert_equal users(:one), sub.user
    assert_equal session, sub.session
    assert_not_nil sub.last_used_at

    assert_not PushSubscription.new(user: users(:one), **params, endpoint: "http://fcm.googleapis.com/fcm/send/1").valid?
    assert_not PushSubscription.new(user: users(:one), **params, endpoint: "https://fcm.googleapis.com:8443/fcm/send/1").valid?
    assert_not PushSubscription.new(user: users(:one), **params, endpoint: "https://push.example.net/sub").valid?
    assert_not PushSubscription.new(user: users(:one), **params, endpoint: "https://localhost/sub").valid?
    assert_not PushSubscription.new(user: users(:one), **params, endpoint: "https://push.internal/sub").valid?
    assert_not PushSubscription.new(user: users(:one), **params, p256dh: "not-a-key").valid?
    assert_not PushSubscription.new(user: users(:one), **params, p256dh: Base64.urlsafe_encode64("\x04".b + "\x00".b * 64, padding: false)).valid?
    assert_not PushSubscription.new(user: users(:one), **params, p256dh: Base64.urlsafe_encode64("\x04".b + "\x01".b * 64, padding: false)).valid?
    assert_not PushSubscription.new(user: users(:one), **params, auth: "short").valid?
    assert_not PushSubscription.new(user: users(:one), session: users(:two).sessions.create!, **params).valid?
  end

  test "accepts allowed push service hosts" do
    [
      "https://fcm.googleapis.com/fcm/send/abc",
      "https://updates.push.services.mozilla.com/wpush/v2/abc",
      "https://web.push.apple.com/Qabc",
      "https://api.push.apple.com/3/device/abc",
      "https://wns2-bl2p.notify.windows.com/w/?token=abc"
    ].each do |endpoint|
      params = sample_push_subscription_params(endpoint: endpoint)
      assert PushSubscription.new(user: users(:one), **params).valid?, "expected #{endpoint} to be valid"
    end
  end

  test "subscribe! refuses taking over another user's endpoint unless replace is true" do
    params = sample_push_subscription_params
    first = PushSubscription.subscribe!(user: users(:one), **params)
    updated_keys = sample_push_subscription_params(endpoint: params[:endpoint])

    assert_raises(ActiveRecord::RecordInvalid) do
      PushSubscription.subscribe!(user: users(:two), **updated_keys)
    end
    assert_equal users(:one), first.reload.user

    second = PushSubscription.subscribe!(user: users(:two), **updated_keys, replace: true)
    assert_equal first.id, second.id
    assert_equal users(:two), second.reload.user
    assert_equal updated_keys[:p256dh], second.p256dh
  end

  test "destroying or purging a session removes only its push subscriptions" do
    session_one = users(:one).sessions.create!
    session_two = users(:one).sessions.create!
    sub_one = PushSubscription.subscribe!(user: users(:one), session: session_one, **sample_push_subscription_params)
    sub_two = PushSubscription.subscribe!(user: users(:one), session: session_two, **sample_push_subscription_params)

    session_one.destroy!
    assert_not PushSubscription.exists?(sub_one.id)
    assert PushSubscription.exists?(sub_two.id)

    session_two.update_column(:last_active_at, 91.days.ago)
    Session.purge
    assert_not PushSubscription.exists?(sub_two.id)
  end

  test "changing password triggers end_connections and removes sessioned and legacy push subscriptions" do
    session = users(:two).sessions.create!
    bound = PushSubscription.subscribe!(user: users(:two), session: session, **sample_push_subscription_params)
    legacy = PushSubscription.subscribe!(user: users(:two), **sample_push_subscription_params)
    assert_nil legacy.session_id

    users(:two).update!(password: "a-brand-new-password-123")

    assert_not PushSubscription.exists?(bound.id)
    assert_not PushSubscription.exists?(legacy.id)
  end

  test "deactivating a user removes their push subscriptions" do
    params = sample_push_subscription_params
    PushSubscription.subscribe!(user: users(:two), **params)
    assert_equal 1, users(:two).push_subscriptions.count

    users(:two).deactivate!
    assert_equal 0, users(:two).push_subscriptions.count
  end
end
