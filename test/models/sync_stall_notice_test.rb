# frozen_string_literal: true

require "test_helper"

class SyncStallNoticeTest < ActiveSupport::TestCase
  setup do
    @mail = mails_accounts(:primary)
    @tool = @mail.tool
    @tool.collaborators.create!(user: users(:two), role: "collaborator")
  end

  test "a mailbox a day without a sync is told to its tool's owners once" do
    @mail.update!(last_synced_at: 25.hours.ago, sync_status: "error", sync_error: Mails::Account::AUTHENTICATION_FAILED)

    assert_difference -> { users(:one).notifications.count }, 1 do
      @mail.tell_owners_of_stall
      @mail.tell_owners_of_stall
    end
    assert_equal 0, users(:two).notifications.count

    notification = users(:one).notifications.last
    assert_match "Mail for testuser@example.com hasn't synced since", notification.message
    assert_match Mails::Account::AUTHENTICATION_FAILED, notification.message
    assert_equal "/tools/#{@tool.id}/edit?tab=email", notification.url
  end

  test "a mailbox that still hasn't synced a week later is told once more, and then no more" do
    @mail.update!(last_synced_at: 25.hours.ago)
    @mail.tell_owners_of_stall

    travel 6.days
    assert_no_difference(-> { users(:one).notifications.count }) { @mail.tell_owners_of_stall }
    travel 2.days
    assert_difference(-> { users(:one).notifications.count }, 1) { @mail.tell_owners_of_stall }
    travel 30.days
    assert_no_difference(-> { users(:one).notifications.count }) { @mail.tell_owners_of_stall }
  end

  test "clearing the notifications doesn't bring one back before the week is over, nor after the second" do
    @mail.update!(last_synced_at: 25.hours.ago)
    @mail.tell_owners_of_stall
    told_after = ->(time) do
      users(:one).notifications.delete_all
      travel time
      PurgeNotificationEventsJob.perform_now
      @mail.tell_owners_of_stall
      users(:one).notifications.count
    end

    assert_equal [ 0, 1, 0 ], [ told_after.(2.days), told_after.(6.days), told_after.(30.days) ]
  end

  test "a mailbox that synced again and stalled again is told again" do
    @mail.update!(last_synced_at: 25.hours.ago)
    @mail.tell_owners_of_stall

    @mail.update!(last_synced_at: 26.hours.ago + 1.minute)
    assert_difference -> { users(:one).notifications.count }, 1 do
      @mail.tell_owners_of_stall
    end
  end

  test "a mailbox that synced today, or never did, is told to nobody" do
    @mail.update!(last_synced_at: 23.hours.ago)
    @mail.tell_owners_of_stall
    @mail.update!(last_synced_at: nil)
    @mail.tell_owners_of_stall

    assert_equal 0, Noticed::Event.where(type: "SyncStalledNotifier").count
  end

  test "a mailbox whose sync breaks off after the inbox for a day is told to its owners once" do
    previous, Rails.cache = Rails.cache, ActiveSupport::Cache::MemoryStore.new
    server = FakeImapServer.new(folders: %w[INBOX Sent])
    server.define_singleton_method(:select) { |folder| folder == "Sent" ? raise(Errno::ECONNRESET) : super(folder) }

    connect_to_imap(server) do
      SyncEmailsJob.perform_now(@mail.id)
      travel 23.hours
      SyncEmailsJob.perform_now(@mail.id)
      assert_no_difference(-> { users(:one).notifications.count }) { @mail.reload.tell_owners_of_stall }

      travel 2.hours
      SyncEmailsJob.perform_now(@mail.id)
      assert_difference(-> { users(:one).notifications.count }, 1) { 2.times { @mail.reload.tell_owners_of_stall } }
      assert_match "Connection reset", users(:one).notifications.last.message
    end
  ensure
    Rails.cache = previous
  end

  test "a calendar a day without a sync is told to its owners, with a link to its settings" do
    calendar = calendars_accounts(:icloud_account)
    calendar.update!(last_synced_at: 2.days.ago)

    calendar.tell_owners_of_stall
    calendar.tell_owners_of_stall

    notifications = Noticed::Event.where(type: "SyncStalledNotifier").flat_map(&:notifications)
    assert_equal 1, notifications.size
    assert_match "The calendar hasn't synced since", notifications.first.message
    assert_equal "/tools/#{calendar.tool_id}/edit?tab=calendar", notifications.first.url
  end

  test "the scheduled syncs tell the owners of stalled accounts" do
    @mail.update!(last_synced_at: 25.hours.ago)
    calendars_accounts(:icloud_account).update!(last_synced_at: 25.hours.ago)

    SyncAllEmailsJob.perform_now
    SyncAllCalendarsJob.perform_now

    assert_equal 2, Noticed::Event.where(type: "SyncStalledNotifier").count
  end
end
