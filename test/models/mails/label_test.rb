# frozen_string_literal: true

require "test_helper"

module Mails
  class LabelTest < ActiveSupport::TestCase
    include ActiveJob::TestHelper

    setup do
      @account = mails_accounts(:primary)
      @user = users(:one)
      @message = mails_messages(:inbox_read)
    end

    test "to_imap_atom maps readable names to valid RFC 3501 IMAP atoms" do
      assert_equal "Urgent", Label.to_imap_atom("Urgent")
      assert_equal "Needs_review", Label.to_imap_atom("  Needs   review  ")
      assert_equal "Q1_draft_100x", Label.to_imap_atom('Q1 (draft) 100%*\]{"x}')
      assert_equal "Buro", Label.to_imap_atom("Büro")
      assert_equal "cafe", Label.to_imap_atom("café")
      assert_equal "Flagged", Label.to_imap_atom('\Flagged')
      assert_equal "NIL_", Label.to_imap_atom("NIL")
      assert_equal "nil_", Label.to_imap_atom("nil")

      # Non-Latin scripts get a deterministic ASCII atom
      persian_atom = Label.to_imap_atom("فوری")
      assert Label.valid_imap_atom?(persian_atom)
      assert_equal persian_atom, Label.to_imap_atom("فوری")

      # Blank or atom-specials-only return nil
      assert_nil Label.to_imap_atom("")
      assert_nil Label.to_imap_atom("   ")
      assert_nil Label.to_imap_atom('()*"\%]{')

      # Every produced atom is strictly valid
      [ "Urgent", "Needs review", "Client (VIP)", "café", "فوری", "v1.2/3" ].each do |name|
        atom = Label.to_imap_atom(name)
        assert Label.valid_imap_atom?(atom), "expected #{atom.inspect} for #{name.inspect} to be a valid IMAP atom"
      end
    end

    test "validations reject blank, special-only, reserved status and ignored system keywords" do
      assert_not @account.labels.new(thread_key: @message.thread_key, name: "   ").valid?
      assert_not @account.labels.new(thread_key: @message.thread_key, name: '()*"{%').valid?
      assert_not @account.labels.new(thread_key: @message.thread_key, name: "a" * (Label::MAX_NAME_LENGTH + 1)).valid?

      %w[$Opgepakt $WachtOpOns $WachtOpAnder $Klaar $opgepakt $Junk $NotJunk $Forwarded $MDNSent $MailFlagBit0 $MailFlagBit1 $MailFlagBit2 NonJunk Junk $Phishing].each do |reserved|
        label = @account.labels.new(thread_key: @message.thread_key, name: reserved)
        assert_not label.valid?, "expected #{reserved} to be rejected"
      end
    end

    test "adding a label is idempotent across case and atom equivalents" do
      first = @account.add_label(@message, "Needs review")
      second = @account.add_label(@message, "needs review")
      third = @account.add_label(@message, "Needs_review")

      assert_equal first.id, second.id
      assert_equal first.id, third.id
      assert_equal [ "Needs review" ], @message.labels.pluck(:name)
    end

    test "labels survive archiving, moving, replies and full resync" do
      @account.add_label(@message, "Finance")
      assert_equal [ "Finance" ], @message.labels.pluck(:name)

      @account.archive([ @message ])
      assert_equal [ "Finance" ], @message.reload.labels.pluck(:name)

      @message.move_to_folder!("Receipts", on_server: false)
      assert_equal [ "Finance" ], @message.reload.labels.pluck(:name)

      reply = @account.messages.create!(
        message_id: "<reply-label@example.com>",
        in_reply_to: @message.message_id,
        folder: "INBOX",
        subject: "Re: Your weekly report",
        from_address: "reports@example.com",
        sent_at: Time.current
      )
      assert_equal [ "Finance" ], reply.labels.pluck(:name)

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
      assert_equal [ "Finance" ], resynced.labels.pluck(:name)
    end

    test "search filters conversations by label: operator including spaces, atoms and unicode" do
      unread = mails_messages(:inbox_unread)
      starred = mails_messages(:starred_message)

      @account.add_label(@message, "Needs review")
      @account.add_label(@message, "Finance")
      @account.add_label(unread, "فوری")
      @account.add_label(starred, "Finance")

      assert_equal [ @message.id, mails_messages(:sent_message).id ].sort, @account.messages.search('label:"Needs review"').pluck(:id).sort
      assert_equal [ @message.id, mails_messages(:sent_message).id ].sort, @account.messages.search("label:needs_review").pluck(:id).sort
      assert_equal [ @message.id, mails_messages(:sent_message).id ].sort, @account.messages.search("label:Finance label:Needs_review").pluck(:id).sort
      assert_equal [ unread.id ], @account.messages.search("label:فوری").pluck(:id)
      assert_equal [ starred.id ], @account.messages.search("label:finance is:starred").pluck(:id)
      assert_empty @account.messages.search("label:nonexistent")
    end

    test "note status syncs IMAP status keywords and switches old off when changed" do
      # thread-002 has inbox_read (uid 102, INBOX) and sent_message (uid 104, Sent)
      assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "update_keywords", [ 102 ], "INBOX", [ "$Opgepakt" ], [] ]) do
        assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "update_keywords", [ 104 ], "Sent", [ "$Opgepakt" ], [] ]) do
          @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "Picking up", status: "picked_up")
        end
      end

      clear_enqueued_jobs

      # Note without status does not enqueue IMAP keyword sync
      assert_no_enqueued_jobs only: ImapSyncJob do
        @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "Still working")
      end

      # Changing status removes old keyword and adds new keyword
      done_note = nil
      assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "update_keywords", [ 102 ], "INBOX", [ "$Klaar" ], [ "$Opgepakt" ] ]) do
        assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "update_keywords", [ 104 ], "Sent", [ "$Klaar" ], [ "$Opgepakt" ] ]) do
          done_note = @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "Finished", status: "done")
        end
      end

      clear_enqueued_jobs

      # Deleting the newest status note restores the previous status keyword on IMAP
      assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "update_keywords", [ 102 ], "INBOX", [ "$Opgepakt" ], [ "$Klaar" ] ]) do
        done_note.destroy!
      end

      clear_enqueued_jobs

      # Status "none" removes all four status keywords without adding any new keyword
      all_status_keywords = Label::STATUS_KEYWORDS.values
      clear_note = nil
      assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "update_keywords", [ 102 ], "INBOX", [], all_status_keywords ]) do
        assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "update_keywords", [ 104 ], "Sent", [], all_status_keywords ]) do
          clear_note = @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "Clearing status", status: "none")
        end
      end

      clear_enqueued_jobs

      # Deleting the "none" note restores the previous active status keyword on IMAP
      assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "update_keywords", [ 102 ], "INBOX", [ "$Opgepakt" ], [] ]) do
        clear_note.destroy!
      end
    end

    test "status none clears a synced IMAP ThreadStatus and removes all status keywords on IMAP" do
      @account.thread_statuses.create!(thread_key: @message.thread_key, status: "waiting_on_us")
      assert_equal "waiting_on_us", @message.note_status

      all_status_keywords = Label::STATUS_KEYWORDS.values
      assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "update_keywords", [ 102 ], "INBOX", [], all_status_keywords ]) do
        @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "Clear synced status", status: "none")
      end

      assert_nil @message.note_status
      assert_not @account.thread_statuses.where(thread_key: @message.thread_key).exists?
    end

    test "labels and thread_statuses follow when a message's thread_key changes" do
      reply = @account.messages.create!(
        message_id: "<reply-label-late@example.com>",
        in_reply_to: "<mid-label-late@example.com>",
        folder: "INBOX",
        subject: "Re: Delayed labels",
        from_address: "client@example.com",
        sent_at: 5.minutes.ago
      )
      old_key = reply.thread_key
      assert_equal "<mid-label-late@example.com>", old_key

      @account.add_label(reply, "Urgent")
      @account.add_label(reply, "Needs review")
      @account.thread_statuses.create!(thread_key: old_key, status: "waiting_on_us")

      root = @account.messages.create!(
        message_id: "<root-label-late@example.com>",
        folder: "INBOX",
        subject: "Delayed labels",
        from_address: "client@example.com",
        sent_at: 20.minutes.ago
      )
      @account.messages.create!(
        message_id: "<mid-label-late@example.com>",
        in_reply_to: root.message_id,
        folder: "INBOX",
        subject: "Re: Delayed labels",
        from_address: "client@example.com",
        sent_at: 10.minutes.ago
      )

      reply.update!(thread_id: nil)

      assert_equal root.thread_key, reply.thread_key
      assert_equal [ "Needs review", "Urgent" ], root.labels.pluck(:name)
      assert_equal [ "Needs review", "Urgent" ], reply.labels.pluck(:name)
      assert_equal "waiting_on_us", root.synced_status
      assert_equal "waiting_on_us", root.note_status
      assert_empty @account.labels.where(thread_key: old_key)
      assert_empty @account.thread_statuses.where(thread_key: old_key)
    end

    test "merging threads deduplicates overlapping labels and conflicting thread_statuses" do
      root = @account.messages.create!(
        message_id: "<merge-lbl-root@example.com>",
        folder: "INBOX",
        subject: "Merge labels",
        from_address: "client@example.com",
        sent_at: 30.minutes.ago
      )
      @account.add_label(root, "Urgent")
      @account.add_label(root, "Needs review")
      @account.thread_statuses.create!(thread_key: root.thread_key, status: "picked_up")

      orphan = @account.messages.create!(
        message_id: "<merge-lbl-leaf@example.com>",
        in_reply_to: "<merge-lbl-mid@example.com>",
        folder: "INBOX",
        subject: "Re: Merge labels",
        from_address: "client@example.com",
        sent_at: 15.minutes.ago
      )
      old_key = orphan.thread_key
      @account.add_label(orphan, "urgent")
      @account.add_label(orphan, "Needs_review")
      @account.add_label(orphan, "Finance")
      @account.thread_statuses.create!(thread_key: old_key, status: "waiting_on_other")

      @account.messages.create!(
        message_id: "<merge-lbl-mid@example.com>",
        in_reply_to: root.message_id,
        folder: "INBOX",
        subject: "Re: Merge labels",
        from_address: "client@example.com",
        sent_at: 20.minutes.ago
      )

      orphan.update!(thread_id: nil)

      assert_equal root.thread_key, orphan.thread_key
      assert_equal [ "Finance", "Needs review", "Urgent" ], root.labels.pluck(:name)
      assert_equal "picked_up", root.synced_status
      assert_empty @account.labels.where(thread_key: old_key)
      assert_empty @account.thread_statuses.where(thread_key: old_key)
    end

    test "changing one message's thread_key does not move labels or thread_status while another message still uses the old key" do
      staying = @account.messages.create!(
        message_id: "<stay-lbl-1@example.com>",
        thread_id: "shared-label-thread",
        folder: "INBOX",
        subject: "Shared labels",
        from_address: "client@example.com",
        sent_at: 20.minutes.ago
      )
      moving = @account.messages.create!(
        message_id: "<move-lbl-1@example.com>",
        thread_id: "shared-label-thread",
        folder: "INBOX",
        subject: "Shared labels",
        from_address: "client@example.com",
        sent_at: 10.minutes.ago
      )
      @account.add_label(staying, "Finance")
      @account.thread_statuses.create!(thread_key: "shared-label-thread", status: "waiting_on_us")

      moving.update!(thread_id: "new-label-thread")

      assert_equal [ "Finance" ], staying.labels.pluck(:name)
      assert_equal "waiting_on_us", staying.synced_status
      assert_empty moving.labels
      assert_nil moving.synced_status
    end

    test "keywords are not enqueued for accounts whose server does not support custom keywords" do
      @account.update!(supports_keywords: false)

      assert_no_enqueued_jobs only: ImapSyncJob do
        @account.add_label(@message, "LocalOnly")
        @account.remove_label(@message, "LocalOnly")
        @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "Done", status: "done")
        @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "Clear", status: "none")
      end
    end
  end
end
