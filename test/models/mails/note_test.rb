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

    test "a body counts a line break as one character, as the field that sent it did" do
      body = "#{"x" * 1990}#{"\r\n" * 10}".delete_suffix("\r\n") + "y"
      note = @account.notes.new(thread_key: @message.thread_key, user: @user, body: body)

      assert note.valid?, note.errors.full_messages.to_sentence
      assert_not_includes note.body, "\r"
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

    test "validations enforce body presence unless status is set, length limit and allowed statuses" do
      blank = @account.notes.new(thread_key: @message.thread_key, user: @user, body: "   ")
      assert_not blank.valid?
      assert_includes blank.errors[:body], "can't be blank"

      status_only = @account.notes.new(thread_key: @message.thread_key, user: @user, body: "   ", status: "picked_up")
      assert status_only.valid?
      assert_equal "", status_only.body
      assert status_only.status_only?

      omitted_body = @account.notes.create!(thread_key: @message.thread_key, user: @user, status: "waiting_on_us")
      assert_equal "", omitted_body.body
      assert omitted_body.status_only?

      too_long = @account.notes.new(thread_key: @message.thread_key, user: @user, body: "a" * (Note::MAX_BODY_LENGTH + 1))
      assert_not too_long.valid?

      bad_status = @account.notes.new(thread_key: @message.thread_key, user: @user, body: "Hi", status: "invalid")
      assert_not bad_status.valid?

      valid_blank_status = @account.notes.new(thread_key: @message.thread_key, user: @user, body: "Hi", status: "")
      assert valid_blank_status.valid?
      assert_nil valid_blank_status.status
    end

    test "summaries_for keeps the newest note with text when followed by a status-only note" do
      msg1 = mails_messages(:inbox_unread)
      msg2 = mails_messages(:inbox_read)

      text_note = @account.notes.create!(thread_key: msg1.thread_key, user: @user, body: "Real context note", status: "picked_up", created_at: 5.minutes.ago)
      move_note = @account.notes.create!(thread_key: msg1.thread_key, user: @user, body: "", status: "waiting_on_other", created_at: 1.minute.ago)
      only_status = @account.notes.create!(thread_key: msg2.thread_key, user: @user, body: "", status: "done", created_at: 1.minute.ago)

      summaries = Note.summaries_for(@account, [ msg1.thread_key, msg2.thread_key ])

      assert_equal text_note, summaries.dig(msg1.thread_key, :latest_note)
      assert_equal "waiting_on_other", summaries.dig(msg1.thread_key, :status)
      assert_equal move_note, summaries.dig(msg1.thread_key, :status_note)

      assert_nil summaries.dig(msg2.thread_key, :latest_note)
      assert_equal "done", summaries.dig(msg2.thread_key, :status)
      assert_equal only_status, summaries.dig(msg2.thread_key, :status_note)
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

    test "notes follow when a reply with only In-Reply-To is later linked to the root thread" do
      reply = @account.messages.create!(
        message_id: "<reply-late@example.com>",
        in_reply_to: "<mid-late@example.com>",
        folder: "INBOX",
        subject: "Re: Delayed thread",
        from_address: "client@example.com",
        sent_at: 5.minutes.ago
      )
      assert_equal "<mid-late@example.com>", reply.thread_key

      note = @account.notes.create!(thread_key: reply.thread_key, user: @user, body: "Following up", status: "picked_up")

      root = @account.messages.create!(
        message_id: "<root-late@example.com>",
        folder: "INBOX",
        subject: "Delayed thread",
        from_address: "client@example.com",
        sent_at: 20.minutes.ago
      )
      @account.messages.create!(
        message_id: "<mid-late@example.com>",
        in_reply_to: root.message_id,
        folder: "INBOX",
        subject: "Re: Delayed thread",
        from_address: "client@example.com",
        sent_at: 10.minutes.ago
      )

      # Resync recomputes thread_id by clearing it before save
      reply.update!(thread_id: nil)

      assert_equal root.thread_key, reply.thread_key
      assert_equal root.thread_key, note.reload.thread_key
      assert_equal [ note ], reply.notes.to_a
      assert_equal [ note ], root.notes.to_a
    end

    test "merging two conversations preserves notes from both" do
      root = @account.messages.create!(
        message_id: "<merge-root@example.com>",
        folder: "INBOX",
        subject: "Merge thread",
        from_address: "client@example.com",
        sent_at: 30.minutes.ago
      )
      root_note = @account.notes.create!(thread_key: root.thread_key, user: @user, body: "Root note", status: "picked_up", created_at: 25.minutes.ago)

      orphan = @account.messages.create!(
        message_id: "<merge-leaf@example.com>",
        in_reply_to: "<merge-mid@example.com>",
        folder: "INBOX",
        subject: "Re: Merge thread",
        from_address: "client@example.com",
        sent_at: 15.minutes.ago
      )
      orphan_note = @account.notes.create!(thread_key: orphan.thread_key, user: @user, body: "Orphan note", status: "waiting_on_other", created_at: 10.minutes.ago)

      @account.messages.create!(
        message_id: "<merge-mid@example.com>",
        in_reply_to: root.message_id,
        folder: "INBOX",
        subject: "Re: Merge thread",
        from_address: "client@example.com",
        sent_at: 20.minutes.ago
      )

      orphan.update!(thread_id: nil)

      assert_equal root.thread_key, orphan.thread_key
      assert_equal [ root_note, orphan_note ], root.notes.to_a
      assert_equal "waiting_on_other", root.note_status
    end

    test "changing one message's thread_key does not steal notes while another message still uses the old key" do
      staying = @account.messages.create!(
        message_id: "<stay-1@example.com>",
        thread_id: "shared-old-thread",
        folder: "INBOX",
        subject: "Shared",
        from_address: "client@example.com",
        sent_at: 20.minutes.ago
      )
      moving = @account.messages.create!(
        message_id: "<move-1@example.com>",
        thread_id: "shared-old-thread",
        folder: "INBOX",
        subject: "Shared",
        from_address: "client@example.com",
        sent_at: 10.minutes.ago
      )
      note = @account.notes.create!(thread_key: "shared-old-thread", user: @user, body: "Belongs to thread")

      moving.update!(thread_id: "brand-new-thread")

      assert_equal "shared-old-thread", note.reload.thread_key
      assert_equal [ note ], staying.notes.to_a
      assert_empty moving.notes.to_a
    end

    test "status can be cleared with none until a newer note sets one" do
      @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "Picked up", status: "picked_up", created_at: 5.minutes.ago)
      cleared = @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "Resetting", status: "none", created_at: 4.minutes.ago)
      @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "Plain note", status: nil, created_at: 3.minutes.ago)

      assert_nil @message.note_status
      summaries = Note.summaries_for(@account, [ @message.thread_key ])
      assert_nil summaries.dig(@message.thread_key, :status)
      assert_equal cleared, summaries.dig(@message.thread_key, :status_note)
      assert_nil Note.resolve_status(summaries.dig(@message.thread_key, :status_note), synced_status: "done")

      # Even if a synced ThreadStatus row exists, status "none" wins and stays nil
      @account.thread_statuses.find_or_initialize_by(thread_key: @message.thread_key).update!(status: "waiting_on_us")
      assert_nil @message.note_status
      @account.thread_statuses.where(thread_key: @message.thread_key).delete_all

      reopened = @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "Back on it", status: "waiting_on_us", created_at: 2.minutes.ago)
      assert_equal "waiting_on_us", @message.note_status

      reopened.destroy!
      assert_nil @message.note_status

      cleared.destroy!
      assert_equal "picked_up", @message.note_status
    end

    test "status_stale? is true only when a newer incoming non-draft message arrives after the status note" do
      # inbox_read (reports@example.com, 2h ago) and sent_message (testuser@example.com, 1h ago) share thread-002
      status_note = @account.notes.create!(
        thread_key: @message.thread_key,
        user: @user,
        body: "Waiting on customer",
        status: "waiting_on_other",
        created_at: 90.minutes.ago
      )

      # Own sent reply is newer than status_note, so status is NOT stale
      assert_not Note.status_stale?(status_note, @message.conversation.to_a, account: @account)

      # A draft reply is also ignored
      @account.messages.create!(
        message_id: "<draft-reply-002@local>",
        thread_id: @message.thread_id,
        folder: "Drafts",
        draft: true,
        from_address: "someone-else@example.com",
        subject: "Re: Your weekly report",
        sent_at: 10.minutes.ago
      )
      assert_not Note.status_stale?(status_note, @message.conversation.to_a, account: @account)

      # Mail in Sent from an alias or another mail program is the account's own too
      @account.messages.create!(
        message_id: "<alias-reply-002@example.com>",
        thread_id: @message.thread_id,
        folder: "Sent",
        from_address: "alias@example.com",
        subject: "Re: Your weekly report",
        sent_at: 8.minutes.ago
      )
      assert_not Note.status_stale?(status_note, @message.conversation.to_a, account: @account)
      assert_not Note.status_stale?(status_note, @message.conversation, account: @account)

      # A newer incoming reply with folder NULL is treated the same in both Relation and Array branches
      nil_folder_msg = @account.messages.create!(
        message_id: "<nil-folder-reply-002@example.com>",
        thread_id: @message.thread_id,
        folder: nil,
        from_address: "reports@example.com",
        subject: "Re: Your weekly report",
        sent_at: 6.minutes.ago
      )
      assert Note.status_stale?(status_note, @message.conversation.to_a, account: @account)
      assert Note.status_stale?(status_note, @message.conversation, account: @account)
      nil_folder_msg.destroy!

      # A newer incoming reply from another sender makes status stale
      @account.messages.create!(
        message_id: "<incoming-reply-002@example.com>",
        thread_id: @message.thread_id,
        folder: "INBOX",
        from_address: "reports@example.com",
        subject: "Re: Your weekly report",
        sent_at: 5.minutes.ago
      )
      assert Note.status_stale?(status_note, @message.conversation.to_a, account: @account)
      assert Note.status_stale?(status_note, @message.conversation, account: @account)

      # A newer status note makes it fresh again
      fresh_note = @account.notes.create!(
        thread_key: @message.thread_key,
        user: @user,
        body: "Saw the reply",
        status: "picked_up",
        created_at: 1.minute.ago
      )
      assert_not Note.status_stale?(fresh_note, @message.conversation.to_a, account: @account)

      # Clearing status is never stale
      cleared_note = @account.notes.create!(
        thread_key: @message.thread_key,
        user: @user,
        body: "Clearing",
        status: "none",
        created_at: 2.hours.ago
      )
      assert_not Note.status_stale?(cleared_note, @message.conversation.to_a, account: @account)
    end
  end
end
