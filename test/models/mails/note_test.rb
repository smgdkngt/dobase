# frozen_string_literal: true

require "test_helper"

module Mails
  class NoteTest < ActiveSupport::TestCase
    include QueryCountTestHelper

    setup do
      @account = mails_accounts(:primary)
      @user = users(:one)
      @message = mails_messages(:inbox_read)
    end

    test "thread_key uses thread_id when present and falls back to message_id when blank" do
      assert_equal "thread-002", @message.thread_key

      standalone = Mails::Message.new(account: @account, message_id: "<solo@example.com>", thread_id: nil)
      assert_equal "<solo@example.com>", standalone.thread_key
    end

    test "notes survive archiving, moving, replies and full resync" do
      note = @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "Picked up", status: "picked_up")
      assert_equal [ note ], @message.notes.to_a
      assert_equal "picked_up", @message.note_status

      # Archiving
      @account.archive([ @message ])
      assert_equal [ note ], @message.reload.notes.to_a

      # Moving to another folder
      @message.move_to_folder!("Receipts", on_server: false)
      assert_equal [ note ], @message.reload.notes.to_a

      # A new reply in the same thread
      reply = @account.messages.create!(
        message_id: "<reply-002@example.com>",
        in_reply_to: @message.message_id,
        folder: "INBOX",
        subject: "Re: Your weekly report",
        from_address: "reports@example.com",
        sent_at: Time.current
      )
      assert_equal @message.thread_key, reply.thread_key
      assert_equal [ note ], reply.notes.to_a
      assert_equal "picked_up", reply.note_status

      # Full resync: old rows deleted and re-inserted with the same Message-ID and thread_id
      old_thread_id = @message.thread_id
      old_message_id = @message.message_id
      @message.destroy!
      reply.destroy!

      resynced = @account.messages.create!(
        message_id: old_message_id,
        thread_id: old_thread_id,
        folder: "INBOX",
        subject: "Your weekly report",
        from_address: "reports@example.com",
        sent_at: Time.current
      )
      assert_equal [ note ], resynced.notes.to_a
      assert_equal "picked_up", resynced.note_status
    end

    test "note on a message with nil thread_id is inherited by a reply referencing its message_id" do
      original = @account.messages.create!(
        message_id: "<root-nil@example.com>",
        folder: "INBOX",
        subject: "Initial inquiry",
        from_address: "client@example.com",
        sent_at: 10.minutes.ago
      )
      original.update_column(:thread_id, nil)
      assert_equal "<root-nil@example.com>", original.thread_key

      note = @account.notes.create!(thread_key: original.thread_key, user: @user, body: "Looking into it", status: "picked_up")
      assert_equal [ note ], original.notes.to_a

      reply = @account.messages.create!(
        message_id: "<reply-nil@example.com>",
        in_reply_to: original.message_id,
        folder: "INBOX",
        subject: "Re: Initial inquiry",
        from_address: "client@example.com",
        sent_at: Time.current
      )
      assert_equal original.thread_key, reply.thread_key
      assert_equal [ note ], reply.notes.to_a
      assert_equal "picked_up", reply.note_status
    end

    test "conversation status is the status of the newest note that set one" do
      @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "First", status: "picked_up", created_at: 3.minutes.ago)
      @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "Follow-up without status", status: nil, created_at: 2.minutes.ago)
      assert_equal "picked_up", @message.note_status

      done = @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "All set", status: "done", created_at: 1.minute.ago)
      assert_equal "done", @message.note_status

      done.destroy!
      assert_equal "picked_up", @message.note_status
    end

    test "validations enforce body presence, length limit and allowed statuses" do
      blank = @account.notes.new(thread_key: @message.thread_key, user: @user, body: "   ")
      assert_not blank.valid?
      assert_includes blank.errors[:body], "can't be blank"

      too_long = @account.notes.new(thread_key: @message.thread_key, user: @user, body: "a" * (Note::MAX_BODY_LENGTH + 1))
      assert_not too_long.valid?

      bad_status = @account.notes.new(thread_key: @message.thread_key, user: @user, body: "Hi", status: "invalid")
      assert_not bad_status.valid?

      valid_blank_status = @account.notes.new(thread_key: @message.thread_key, user: @user, body: "Hi", status: "")
      assert valid_blank_status.valid?
      assert_nil valid_blank_status.status
    end

    test "summaries_for loads latest note and latest status for many threads in one note query" do
      msg1 = mails_messages(:inbox_unread)
      msg2 = mails_messages(:inbox_read)
      msg3 = mails_messages(:starred_message)

      @account.notes.create!(thread_key: msg1.thread_key, user: @user, body: "Started", status: "picked_up", created_at: 3.minutes.ago)
      latest1 = @account.notes.create!(thread_key: msg1.thread_key, user: @user, body: "**Waiting** on details\nSecond line", status: nil, created_at: 1.minute.ago)
      latest2 = @account.notes.create!(thread_key: msg2.thread_key, user: @user, body: "Completed", status: "done", created_at: 2.minutes.ago)

      summaries = nil
      queries = count_queries { summaries = Note.summaries_for(@account, [ msg1.thread_key, msg2.thread_key, msg3.thread_key ]) }

      # 1 query for mail_notes + 1 batched preload query for users
      assert_operator queries, :<=, 2
      assert_equal "picked_up", summaries.dig(msg1.thread_key, :status)
      assert_equal latest1, summaries.dig(msg1.thread_key, :latest_note)
      assert_equal "Waiting on details", latest1.first_line
      assert_equal "done", summaries.dig(msg2.thread_key, :status)
      assert_equal latest2, summaries.dig(msg2.thread_key, :latest_note)
      assert_nil summaries[msg3.thread_key]
    end

    test "creating a note does not emit mail.received or mark mail unread" do
      assert @message.read?
      before_received = Event.where(kind: "mail.received").count

      @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "Internal check", status: "waiting_on_us")

      assert_equal before_received, Event.where(kind: "mail.received").count
      assert @message.reload.read?
    end
  end
end
