# frozen_string_literal: true

require "test_helper"

module Mails
  class BoardTest < ActiveSupport::TestCase
    setup do
      @user = users(:one)
      @account = mails_accounts(:primary)
      @account.update_column(:supports_keywords, false)
      # "Done today" is about the day: ten minutes ago is yesterday just after midnight
      travel_to Time.current.noon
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

    test "done column only includes conversations marked done today and hides older done conversations without new replies" do
      today_msg = mails_messages(:inbox_unread)
      today_msg.update!(sent_at: 2.days.ago, created_at: 2.days.ago)
      yesterday_msg = mails_messages(:inbox_read)
      yesterday_msg.update!(sent_at: 2.days.ago, created_at: 2.days.ago)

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

    test "done conversation with a newer inbox reply returns to new, including with archive_on_done enabled" do
      # Case 1: marked done yesterday (note), receives a new reply in inbox today
      old_done = mails_messages(:inbox_read)
      old_done.update!(sent_at: 2.days.ago, created_at: 2.days.ago)
      @account.notes.create!(
        thread_key: old_done.thread_key,
        user: @user,
        body: "Done yesterday",
        status: "done",
        created_at: Time.zone.now.beginning_of_day - 1.hour
      )
      @account.messages.create!(
        message_id: "<reply-to-old-done@example.com>",
        thread_id: old_done.thread_id,
        folder: "INBOX",
        from_address: "reports@example.com",
        from_name: "Reports",
        subject: "Re: Your weekly report",
        sent_at: 10.minutes.ago
      )

      # Case 2: marked done today (note), receives a newer reply in inbox today -> moves from Done to New
      today_done = mails_messages(:inbox_unread)
      today_done.update!(sent_at: 3.hours.ago, created_at: Time.zone.now.beginning_of_day)
      @account.notes.create!(
        thread_key: today_done.thread_key,
        user: @user,
        body: "Done earlier today",
        status: "done",
        created_at: Time.zone.now.beginning_of_day + 1.minute
      )
      @account.messages.create!(
        message_id: "<reply-to-today-done@example.com>",
        thread_id: today_done.thread_id,
        folder: "INBOX",
        from_address: "sender@example.com",
        from_name: "Sender",
        subject: "Re: Welcome to Dobase",
        sent_at: Time.zone.now.beginning_of_day + 5.minutes,
        created_at: Time.zone.now.beginning_of_day + 5.minutes
      )

      # Case 3: synced done status from yesterday receives a newer reply in inbox today
      synced_done = mails_messages(:starred_message)
      synced_done.update!(sent_at: 2.days.ago, created_at: 2.days.ago)
      ts = @account.thread_statuses.create!(thread_key: synced_done.thread_key, status: "done")
      ts.update_column(:updated_at, Time.zone.now.beginning_of_day - 2.hours)
      @account.messages.create!(
        message_id: "<reply-to-synced-done@example.com>",
        thread_id: synced_done.thread_id,
        folder: "INBOX",
        from_address: "boss@example.com",
        from_name: "Boss",
        subject: "Re: Important",
        sent_at: 5.minutes.ago
      )

      columns = Board.new(@account).columns.index_by(&:key)
      new_ids = columns["new"].conversations.map { |c| c[:thread_id] }
      done_ids = columns["done"].conversations.map { |c| c[:thread_id] }

      assert_includes new_ids, old_done.thread_id
      assert_includes new_ids, today_done.thread_id
      assert_includes new_ids, synced_done.thread_id
      assert_not_includes done_ids, old_done.thread_id
      assert_not_includes done_ids, today_done.thread_id
      assert_not_includes done_ids, synced_done.thread_id
    end

    test "done conversation reopens to new based on arrival created_at even when reply sent_at precedes done status" do
      now = Time.zone.now.beginning_of_day + 12.hours
      done_at = now - 30.minutes

      reopened = mails_messages(:inbox_read)
      reopened.update!(sent_at: now - 3.hours, created_at: now - 3.hours)
      @account.notes.create!(thread_key: reopened.thread_key, user: @user, body: "", status: "done", created_at: done_at)

      # Reply has Date header (sent_at) before the done note, but arrived in Dobase (created_at) after it
      @account.messages.create!(
        message_id: "<delayed-reply@example.com>",
        thread_id: reopened.thread_id,
        folder: "INBOX",
        from_address: "reports@example.com",
        from_name: "Reports",
        subject: "Re: Your weekly report",
        sent_at: done_at - 1.hour,
        created_at: done_at + 10.minutes
      )

      # Skewed future Date header on an already-present message must NOT reopen a done conversation
      skewed = mails_messages(:inbox_unread)
      skewed.update!(sent_at: done_at + 1.hour, created_at: done_at - 2.hours)
      @account.notes.create!(thread_key: skewed.thread_key, user: @user, body: "", status: "done", created_at: done_at)

      columns = Board.new(@account, now: now).columns.index_by(&:key)
      new_ids = columns["new"].conversations.map { |c| c[:thread_id] }
      done_ids = columns["done"].conversations.map { |c| c[:thread_id] }

      assert_includes new_ids, reopened.thread_id
      assert_not_includes done_ids, reopened.thread_id
      assert_includes done_ids, skewed.thread_id
      assert_not_includes new_ids, skewed.thread_id
    end

    test "archived done conversation reappears in new when a reply arrives with archive_on_done enabled" do
      @account.update!(archive_on_done: true)
      original = mails_messages(:inbox_read)
      original.update!(sent_at: 2.days.ago, created_at: 2.days.ago)

      # Yesterday: marked done and archived
      @account.archive([ original ])
      @account.notes.create!(
        thread_key: original.thread_key,
        user: @user,
        body: "",
        status: "done",
        created_at: Time.zone.now.beginning_of_day - 1.hour
      )

      # Before reply: not in new or done
      before_cols = Board.new(@account).columns.index_by(&:key)
      assert_not_includes before_cols["new"].conversations.map { |c| c[:thread_id] }, original.thread_id
      assert_not_includes before_cols["done"].conversations.map { |c| c[:thread_id] }, original.thread_id

      # Today: new reply arrives in inbox (unarchived)
      @account.messages.create!(
        message_id: "<reply-after-archive-done@example.com>",
        thread_id: original.thread_id,
        folder: "INBOX",
        archived: false,
        from_address: "reports@example.com",
        from_name: "Reports",
        subject: "Re: Your weekly report",
        sent_at: 5.minutes.ago
      )

      after_cols = Board.new(@account).columns.index_by(&:key)
      assert_includes after_cols["new"].conversations.map { |c| c[:thread_id] }, original.thread_id
      assert_not_includes after_cols["done"].conversations.map { |c| c[:thread_id] }, original.thread_id
    end

    test "clearing status with none returns an inbox conversation to new even if a synced thread status exists" do
      message = mails_messages(:inbox_unread)
      @account.thread_statuses.create!(thread_key: message.thread_key, status: "picked_up")
      @account.notes.create!(thread_key: message.thread_key, user: @user, body: "Status: New", status: Note::CLEAR_STATUS)

      columns = Board.new(@account).columns.index_by(&:key)

      assert_includes columns["new"].conversations.map { |c| c[:thread_id] }, message.thread_id
      assert_not_includes columns["picked_up"].conversations.map { |c| c[:thread_id] }, message.thread_id
    end

    test "uses synced IMAP thread status when no note sets a status and requires today activity for synced done" do
      now = Time.zone.now.beginning_of_day + 10.hours
      picked = mails_messages(:inbox_unread)
      done_old_status = mails_messages(:inbox_read)
      done_old_status.update!(sent_at: now - 3.days, created_at: now - 3.days)

      # First sync case: synced done status seen today, but message is from days ago -> hidden from Done
      done_first_sync = @account.messages.create!(
        message_id: "<first-sync-done@example.com>",
        thread_id: "thread-first-sync-done",
        folder: "INBOX",
        from_address: "old@example.com",
        subject: "Old finished thread",
        sent_at: now - 3.days,
        created_at: now - 3.days
      )

      # Synced done seen today AND conversation has a message from today -> shown in Done
      done_today_synced = @account.messages.create!(
        message_id: "<today-sync-done@example.com>",
        thread_id: "thread-today-sync-done",
        folder: "INBOX",
        from_address: "fresh@example.com",
        subject: "Finished today on server",
        sent_at: now - 2.hours,
        created_at: now - 2.hours
      )

      @account.thread_statuses.create!(thread_key: picked.thread_key, status: "waiting_on_us")
      ts_old = @account.thread_statuses.create!(thread_key: done_old_status.thread_key, status: "done")
      ts_old.update_column(:updated_at, now - 2.days)
      ts_first = @account.thread_statuses.create!(thread_key: done_first_sync.thread_key, status: "done")
      ts_first.update_column(:updated_at, now - 30.minutes)
      ts_today = @account.thread_statuses.create!(thread_key: done_today_synced.thread_key, status: "done")
      ts_today.update_column(:updated_at, now - 30.minutes)

      columns = Board.new(@account, now: now).columns.index_by(&:key)

      assert_equal [ picked.thread_id ], columns["waiting_on_us"].conversations.map { |c| c[:thread_id] }
      assert_equal [ done_today_synced.thread_id ], columns["done"].conversations.map { |c| c[:thread_id] }
      new_ids = columns["new"].conversations.map { |c| c[:thread_id] }
      assert_not_includes new_ids, done_old_status.thread_id
      assert_not_includes new_ids, done_first_sync.thread_id
    end

    test "can_move_to_new? is true for inbox and archived inbox conversations, false for sent-only and custom folders" do
      inbox_msg = mails_messages(:inbox_read)
      archived_msg = mails_messages(:archived_message)
      sent_only = @account.messages.create!(
        message_id: "<sent-only-check@example.com>",
        thread_id: "thread-sent-only-check",
        folder: "Sent",
        from_address: @account.email_address,
        subject: "Sent only",
        sent_at: 2.hours.ago
      )
      custom_only = @account.messages.create!(
        message_id: "<custom-only-check@example.com>",
        thread_id: "thread-custom-only-check",
        folder: "Clients",
        from_address: "client@example.com",
        subject: "Custom only",
        sent_at: 2.hours.ago
      )

      assert Board.can_move_to_new?(@account, [ inbox_msg ])
      assert Board.can_move_to_new?(@account, [ archived_msg ])
      assert_not Board.can_move_to_new?(@account, [ sent_only ])
      assert_not Board.can_move_to_new?(@account, [ custom_only ])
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

    test "card previews strip invisible padding characters and Unicode whitespace" do
      mails_messages(:inbox_unread).update!(body_plain: "\u00A0\u034F\u200C\u2800 Beste,\u00A0Je bestelling is onderweg!")

      new_col = Board.new(@account).columns.find { |c| c.key == "new" }
      card = new_col.conversations.find { |c| c[:thread_id] == mails_messages(:inbox_unread).thread_id }

      assert_equal "Beste, Je bestelling is onderweg!", card[:preview]
    end

    test "card previews survive newsletters with more than 1000 characters of preheader padding" do
      padding = "\u200C\u00A0" * 600
      mails_messages(:inbox_unread).update!(body_plain: "#{padding}Actual newsletter opening line")

      new_col = Board.new(@account).columns.find { |c| c.key == "new" }
      card = new_col.conversations.find { |c| c[:thread_id] == mails_messages(:inbox_unread).thread_id }

      assert_equal "Actual newsletter opening line", card[:preview]
    end
  end
end
