# frozen_string_literal: true

require "test_helper"

class SessionTest < ActiveSupport::TestCase
  include ActionCable::TestHelper

  setup do
    @user = users(:one)
  end

  test "sets last_active_at on creation" do
    session = @user.sessions.create!

    assert_not_nil session.last_active_at
  end

  test "record_activity updates at most once per five minutes" do
    session = @user.sessions.create!
    first_seen = session.last_active_at

    travel 2.minutes do
      session.record_activity
      assert_equal first_seen, session.reload.last_active_at
    end

    travel 6.minutes do
      session.record_activity
      assert_operator session.reload.last_active_at, :>, first_seen
    end
  end

  test "stale? is true after 90 days of inactivity" do
    active = @user.sessions.create!(last_active_at: 89.days.ago)
    expired = @user.sessions.create!(last_active_at: 91.days.ago)
    legacy_expired = @user.sessions.create!
    legacy_expired.update_columns(last_active_at: nil, created_at: 91.days.ago)

    assert_not active.stale?
    assert expired.stale?
    assert legacy_expired.stale?
  end

  test "purge deletes sessions inactive for more than 90 days" do
    active = @user.sessions.create!(last_active_at: 10.days.ago)
    expired = @user.sessions.create!(last_active_at: 91.days.ago)
    legacy_expired = @user.sessions.create!
    legacy_expired.update_columns(last_active_at: nil, created_at: 95.days.ago)

    Session.purge

    assert Session.exists?(active.id)
    assert_not Session.exists?(expired.id)
    assert_not Session.exists?(legacy_expired.id)
  end

  test "ordered sorts by most recently active first" do
    older = @user.sessions.create!(last_active_at: 2.hours.ago)
    newer = @user.sessions.create!(last_active_at: 5.minutes.ago)

    assert_equal [ newer.id, older.id ], @user.sessions.ordered.where(id: [ older.id, newer.id ]).pluck(:id)
  end

  test "a session that is cleaned up closes its pages' connections too" do
    @user.sessions.create!(last_active_at: 91.days.ago)
    pages = ActionCable.server.remote_connections.where(current_user: @user, access_token: nil).send(:internal_channel)

    assert_broadcast_on(pages, type: "disconnect", reconnect: true) { Session.purge }
  end
end
