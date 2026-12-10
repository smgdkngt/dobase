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

    test "flags come from the server as bytes, and become labels and a status all the same" do
      flags = [ :Seen, "Offerte".b, "$Klaar".b, "Caf\xC3\xA9".b, "bad\xFF".b ]

      extracted = Label.extract_from_flags(flags)
      assert_equal [ "done" ], extracted[:statuses]
      assert extracted[:keywords].all? { |keyword| keyword.encoding == Encoding::UTF_8 && keyword.valid_encoding? }

      Label.import_from_imap(@account, @message.thread_key, extracted[:keywords])
      names = Label.where(mail_account_id: @account.id, thread_key: @message.thread_key).pluck(:name)
      assert_includes names, "Offerte"
      assert_includes names, "Café"
      assert_equal "Cafe", Label.to_imap_atom("Caf\xC3\xA9".b)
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

    test "validations reject blank, double quotes, special-only, reserved status and ignored system keywords" do
      assert_not @account.labels.new(thread_key: @message.thread_key, name: "   ").valid?

      quoted = @account.labels.new(thread_key: @message.thread_key, name: 'Needs "review"')
      assert_not quoted.valid?
      assert_includes quoted.errors[:name], "cannot contain double quotes"

      special_only = @account.labels.new(thread_key: @message.thread_key, name: '()*\%]{')
      assert_not special_only.valid?
      assert_includes special_only.errors[:name], "must contain letters or numbers"

      assert_not @account.labels.new(thread_key: @message.thread_key, name: "a" * (Label::MAX_NAME_LENGTH + 1)).valid?

      %w[
        $Opgepakt $WachtOpOns $WachtOpAnder $Klaar $opgepakt
        $Junk $NotJunk $Forwarded $MDNSent $MailFlagBit0 $MailFlagBit1 $MailFlagBit2
        $Phishing $NotPhishing $Important $label1 $HasAttachment $Muted $CustomFlag
        NonJunk Junk NotJunk Forwarded MDNSent
      ].each do |reserved|
        label = @account.labels.new(thread_key: @message.thread_key, name: reserved)
        assert_not label.valid?, "expected #{reserved} to be rejected"
        assert_includes label.errors[:name], "is reserved for mail system flags"
      end

      # Validation messages are translated in other locales including Dutch and Persian
      I18n.with_locale(:nl) do
        label = @account.labels.new(thread_key: @message.thread_key, name: 'Needs "review"')
        assert_not label.valid?
        assert_includes label.errors[:name], "mag geen aanhalingstekens bevatten"
      end

      I18n.with_locale(:fa) do
        q_label = @account.labels.new(thread_key: @message.thread_key, name: 'Needs "review"')
        assert_not q_label.valid?
        assert_includes q_label.errors[:name], "نمی‌تواند شامل گیومه دوتایی باشد"

        s_label = @account.labels.new(thread_key: @message.thread_key, name: "()*")
        assert_not s_label.valid?
        assert_includes s_label.errors[:name], "باید شامل حروف یا اعداد باشد"

        r_label = @account.labels.new(thread_key: @message.thread_key, name: "$Opgepakt")
        assert_not r_label.valid?
        assert_includes r_label.errors[:name], "برای پرچم‌های سیستمی ایمیل رزرو شده است"
      end
    end

    test "adding a label is idempotent across case, atom equivalents, and concurrent RecordNotUnique races" do
      first = @account.add_label(@message, "Needs review")
      second = @account.add_label(@message, "needs review")
      third = @account.add_label(@message, "Needs_review")

      assert_equal first.id, second.id
      assert_equal first.id, third.id
      assert_equal [ "Needs review" ], @message.labels.pluck(:name)

      # Simulate a concurrent insert racing past the initial lookup
      existing = @account.labels.create!(thread_key: @message.thread_key, name: "RaceLabel")
      raced_account = Mails::Account.find(@account.id)
      original_labels = raced_account.labels
      calls = 0
      raced_account.define_singleton_method(:labels) do
        calls += 1
        if calls <= 2
          proxy = Object.new
          proxy.define_singleton_method(:where) { |*| [] }
          proxy.define_singleton_method(:create!) { |*| raise ActiveRecord::RecordNotUnique, "UNIQUE constraint failed" }
          proxy
        else
          original_labels
        end
      end

      assert_equal existing.id, raced_account.add_label(@message, "RaceLabel").id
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
      expected_targets = {
        "INBOX" => { "uids" => [ 102 ], "message_ids" => [] },
        "Sent" => { "uids" => [ 104 ], "message_ids" => [] }
      }

      assert_enqueued_jobs 1, only: ImapSyncJob do
        assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "update_thread_keywords", nil, nil, expected_targets, [ "$Opgepakt" ], [] ]) do
          @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "Picking up", status: "picked_up")
        end
      end

      clear_enqueued_jobs

      # Note without status does not enqueue IMAP keyword sync
      assert_no_enqueued_jobs only: ImapSyncJob do
        @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "Still working")
      end

      # Changing status removes old keyword and adds new keyword in a single job
      done_note = nil
      assert_enqueued_jobs 1, only: ImapSyncJob do
        assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "update_thread_keywords", nil, nil, expected_targets, [ "$Klaar" ], [ "$Opgepakt" ] ]) do
          done_note = @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "Finished", status: "done")
        end
      end

      clear_enqueued_jobs

      # Deleting the newest status note restores the previous status keyword on IMAP
      assert_enqueued_jobs 1, only: ImapSyncJob do
        assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "update_thread_keywords", nil, nil, expected_targets, [ "$Opgepakt" ], [ "$Klaar" ] ]) do
          done_note.destroy!
        end
      end

      clear_enqueued_jobs

      # Status "none" removes all four status keywords without adding any new keyword
      all_status_keywords = Label::STATUS_KEYWORDS.values
      clear_note = nil
      assert_enqueued_jobs 1, only: ImapSyncJob do
        assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "update_thread_keywords", nil, nil, expected_targets, [], all_status_keywords ]) do
          clear_note = @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "Clearing status", status: "none")
        end
      end

      clear_enqueued_jobs

      # Deleting the "none" note restores the previous active status keyword on IMAP
      assert_enqueued_jobs 1, only: ImapSyncJob do
        assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "update_thread_keywords", nil, nil, expected_targets, [ "$Opgepakt" ], [] ]) do
          clear_note.destroy!
        end
      end
    end

    test "status none clears a synced IMAP ThreadStatus and removes all status keywords on IMAP" do
      @account.thread_statuses.create!(thread_key: @message.thread_key, status: "waiting_on_us")
      assert_equal "waiting_on_us", @message.note_status

      expected_targets = {
        "INBOX" => { "uids" => [ 102 ], "message_ids" => [] },
        "Sent" => { "uids" => [ 104 ], "message_ids" => [] }
      }
      all_status_keywords = Label::STATUS_KEYWORDS.values
      assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "update_thread_keywords", nil, nil, expected_targets, [], all_status_keywords ]) do
        @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "Clear synced status", status: "none")
      end

      assert_nil @message.note_status
      assert_nil @message.synced_status
      assert_not @account.thread_statuses.active.where(thread_key: @message.thread_key).exists?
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
