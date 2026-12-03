# frozen_string_literal: true

require "test_helper"

class PurgeSessionsJobTest < ActiveJob::TestCase
  test "removes sessions inactive for more than 90 days and keeps active ones" do
    user = users(:one)
    active = user.sessions.create!(last_active_at: 1.day.ago)
    stale = user.sessions.create!(last_active_at: 91.days.ago)

    PurgeSessionsJob.perform_now

    assert Session.exists?(active.id)
    assert_not Session.exists?(stale.id)
  end
end
