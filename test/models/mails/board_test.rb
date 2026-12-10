# frozen_string_literal: true

require "test_helper"

module Mails
  class BoardTest < ActiveSupport::TestCase
    setup do
      @user = users(:one)
      @account = mails_accounts(:primary)
      @account.update_column(:supports_keywords, false)
    end

    test "groups conversations into the five columns according to status and folder rules" do
      # New: unarchived inbox messages with no status
      inbox_unread = mails_messages(:inbox_unread)
      inbox_read = mails_messages(:inbox_read)
      starred = mails_messages(:starred_message)
      archived = mails_messages(:archived_message)
      trashed = mails_messages(:trashed_message)
      draft = mails_messages(:draft_message)

      custom_msg = @account.messages.create!(
        message_id: "<custom-001@example.com>",
        thread_id: "thread-custom-001",
        folder: "Clients",
        from_address: "client@example.com",
        from_name: "Client",
        subject: "Project scope",
        sent_at: 2.hours.ago
      )

      sent_only = @account.messages.create!(
        message_id: "<sent-only@example.com>",
        thread_id: "thread-sent-only",
        folder: "Sent",
        from_address: @account.email_address,
        from_name: "Test User",
        subject: "Proposal sent",
        sent_at: 4.hours.ago
      )

      junk_msg = @account.messages.create!(
        message_id: "<junk-001@example.com>",
        thread_id: "thread-junk-001",
        folder: Account::JUNK,
        from_address: "spam@bad.example",
        from_name: "Spam",
        subject: "Free prize",
        sent_at: 1.hour.ago
      )

      # Statuses across folders:
      # - inbox_read -> picked_up
      # - custom_msg -> waiting_on_us
      # - sent_only -> waiting_on_other
      # - archived -> done (today!)
      # - trashed and junk_msg even WITH a status note must NEVER appear
      @account.notes.create!(thread_key: inbox_read.thread_key, user: @user, body: "Working on it", status: "picked_up", created_at: 30.minutes.ago)
      @account.notes.create!(thread_key: custom_msg.thread_key, user: @user, body: "Need review", status: "waiting_on_us", created_at: 20.minutes.ago)
      @account.notes.create!(thread_key: sent_only.thread_key, user: @user, body: "Waiting for reply", status: "waiting_on_other", created_at: 15.minutes.ago)
      @account.notes.create!(thread_key: archived.thread_key, user: @user, body: "Wrapped up", status: "done", created_at: 10.minutes.ago)
      @account.notes.create!(thread_key: trashed.thread_key, user: @user, body: "Trashed with status", status: "picked_up")
      @account.notes.create!(thread_key: junk_msg.thread_key, user: @user, body: "Junk with status", status: "waiting_on_us")

      columns = Board.new(@account).columns.index_by(&:key)

      assert_equal Board::COLUMNS, columns.keys
      # New: only inbox_unread and starred (newest first); archived, sent_only, custom, draft, trashed, junk excluded
      assert_equal [ inbox_unread.thread_id, starred.thread_id ], columns["new"].conversations.map { |c| c[:thread_id] }
      assert_equal [ inbox_read.thread_id ], columns["picked_up"].conversations.map { |c| c[:thread_id] }
      assert_equal [ custom_msg.thread_id ], columns["waiting_on_us"].conversations.map { |c| c[:thread_id] }
      assert_equal [ sent_only.thread_id ], columns["waiting_on_other"].conversations.map { |c| c[:thread_id] }
      assert_equal [ archived.thread_id ], columns["done"].conversations.map { |c| c[:thread_id] }

      all_thread_ids = columns.values.flat_map { |col| col.conversations.map { |c| c[:thread_id] } }
      assert_not_includes all_thread_ids, trashed.thread_id
      assert_not_includes all_thread_ids, junk_msg.thread_id
      assert_not_includes all_thread_ids, draft.thread_id
    end

    test "done column only includes conversations marked done today and hides older done conversations from new too" do
      today_msg = mails_messages(:inbox_unread)
      yesterday_msg = mails_messages(:inbox_read)

      @account.notes.create!(
        thread_key: today_msg.thread_key,
        user: @user,
        body: "Done today",
        status: "done",
        created_at: Time.zone.now.beginning_of_day + 1.minute
      )
      @account.notes.create!(
        thread_key: yesterday_msg.thread_key,
        user: @user,
        body: "Done yesterday",
        status: "done",
        created_at: Time.zone.now.beginning_of_day - 1.minute
      )

      columns = Board.new(@account).columns.index_by(&:key)

      assert_equal [ today_msg.thread_id ], columns["done"].conversations.map { |c| c[:thread_id] }
      assert_not_includes columns["new"].conversations.map { |c| c[:thread_id] }, yesterday_msg.thread_id
    end

    test "clearing status with none returns an inbox conversation to new even if a synced thread status exists" do
      message = mails_messages(:inbox_unread)
      @account.thread_statuses.create!(thread_key: message.thread_key, status: "picked_up")
      @account.notes.create!(thread_key: message.thread_key, user: @user, body: "Status: New", status: Note::CLEAR_STATUS)

      columns = Board.new(@account).columns.index_by(&:key)

      assert_includes columns["new"].conversations.map { |c| c[:thread_id] }, message.thread_id
      assert_not_includes columns["picked_up"].conversations.map { |c| c[:thread_id] }, message.thread_id
    end

    test "uses synced IMAP thread status when no note sets a status and respects today filter for done" do
      picked = mails_messages(:inbox_unread)
      done_old = mails_messages(:inbox_read)
      @account.thread_statuses.create!(thread_key: picked.thread_key, status: "waiting_on_us")
      ts = @account.thread_statuses.create!(thread_key: done_old.thread_key, status: "done")
      ts.update_column(:updated_at, 2.days.ago)

      columns = Board.new(@account).columns.index_by(&:key)

      assert_equal [ picked.thread_id ], columns["waiting_on_us"].conversations.map { |c| c[:thread_id] }
      assert_empty columns["done"].conversations
      assert_not_includes columns["new"].conversations.map { |c| c[:thread_id] }, done_old.thread_id
    end

    test "limits cards per column and expands with more param" do
      5.times do |i|
        @account.messages.create!(
          message_id: "<bulk-#{i}@example.com>",
          thread_id: "thread-bulk-#{i}",
          folder: "INBOX",
          from_address: "person#{i}@example.com",
          from_name: "Person #{i}",
          subject: "Subject #{i}",
          sent_at: (i + 1).minutes.ago
        )
      end

      board = Board.new(@account, per_column: 3)
      new_col = board.columns.find { |c| c.key == "new" }
      assert_equal 8, new_col.total_count
      assert_equal 3, new_col.conversations.size
      assert new_col.has_more

      expanded = Board.new(@account, more: "new", per_column: 3)
      expanded_new = expanded.columns.find { |c| c.key == "new" }
      assert_equal 8, expanded_new.total_count
      assert_equal 6, expanded_new.conversations.size
      assert expanded_new.has_more

      all_loaded = Board.new(@account, more: "new", limit: 9, per_column: 3)
      all_new = all_loaded.columns.find { |c| c.key == "new" }
      assert_equal 8, all_new.conversations.size
      assert_not all_new.has_more
    end

    test "includes labels, latest note, and stale status flag in constant number of queries" do
      5.times do |i|
        msg = @account.messages.create!(
          message_id: "<perf-#{i}@example.com>",
          thread_id: "thread-perf-#{i}",
          folder: "INBOX",
          from_address: "client#{i}@example.com",
          from_name: "Client #{i}",
          subject: "Thread #{i}",
          sent_at: (20 + i).minutes.ago
        )
        @account.notes.create!(
          thread_key: msg.thread_key,
          user: @user,
          body: "Note #{i}",
          status: "waiting_on_other",
          created_at: 30.minutes.ago
        )
        @account.labels.create!(thread_key: msg.thread_key, name: "VIP")
      end

      queries = []
      callback = ->(_name, _start, _finish, _id, payload) do
        next if payload[:name] == "SCHEMA" || payload[:cached]
        queries << payload[:sql]
      end

      board = nil
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        board = Board.new(@account)
        board.columns
      end

      assert_operator queries.size, :<=, 9, "Expected constant indexed queries (<= 9), got #{queries.size}:\n#{queries.join("\n")}"

      col = board.columns.find { |c| c.key == "waiting_on_other" }
      assert_equal 5, col.conversations.size
      assert col.conversations.all? { |c| c[:labels] == [ "VIP" ] }
      assert col.conversations.all? { |c| c[:status_stale] == true }
      assert col.conversations.all? { |c| c[:latest_note].present? }
    end
  end
end
