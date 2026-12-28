# frozen_string_literal: true

require "test_helper"

module Mails
  class AccountTest < ActiveSupport::TestCase
    include ActiveJob::TestHelper
    setup do
      @account = mails_accounts(:primary)
    end

    test "the archive and trash are synced with the account's own folders, when the server has them" do
      @account.update!(synced_folders: %w[INBOX Sent Archive Clients Trash].to_json, archive_folder: "Archive")
      assert_equal %w[Clients Archive Trash], @account.other_folders_to_sync

      @account.update!(synced_folders: %w[INBOX Sent Archive Clients].to_json, archive_folder: "Done")
      assert_equal %w[Archive Clients], @account.other_folders_to_sync
    end

    test "a folder shows without what the server keeps its folders under" do
      @account.update!(folder_prefix: "INBOX.", synced_folders: %w[INBOX Sent INBOX.Receipts INBOX.Clients INBOX.Clients.Acme Notes].to_json)

      assert_equal "Receipts", @account.folder_without_prefix("INBOX.Receipts")
      assert_equal "Clients.Acme", @account.folder_without_prefix("INBOX.Clients.Acme")
      assert_equal "Notes", @account.folder_without_prefix("Notes")
      assert_equal "INBOX", @account.folder_without_prefix("INBOX")
      assert_equal "", @account.folder_without_prefix(nil)
    end

    test "a folder keeps its whole name where the short one is another folder's" do
      @account.update!(folder_prefix: "INBOX.", synced_folders: %w[INBOX Sent INBOX.Sent INBOX.archive INBOX.Notes Notes INBOX.].to_json)

      # The mail page has a Sent and an Archive itself, and the server a Notes beside the inbox
      %w[INBOX.Sent INBOX.archive INBOX.Notes INBOX.].each { |folder| assert_equal folder, @account.folder_without_prefix(folder) }
    end

    test "a server with its folders beside the inbox shows them as they are" do
      [ nil, "" ].each do |prefix|
        @account.update!(folder_prefix: prefix)
        assert_equal "INBOX.Receipts", @account.folder_without_prefix("INBOX.Receipts")
      end
    end

    test "mail moves to a folder by the server's name or by the name it shows under" do
      @account.update!(folder_prefix: "INBOX.", synced_folders: %w[INBOX Sent INBOX.Receipts INBOX.Notes Notes].to_json)

      assert_equal "INBOX.Receipts", @account.folder_to_move_to("INBOX.Receipts")
      assert_equal "INBOX.Receipts", @account.folder_to_move_to("Receipts")
      assert_equal "Notes", @account.folder_to_move_to("Notes")
      assert_equal "INBOX.Notes", @account.folder_to_move_to("INBOX.Notes")
      assert_nil @account.folder_to_move_to("Clients")
      assert_nil @account.folder_to_move_to("")
    end

    test "trashed mail moves to the server's trash, one move per folder, and can come back from there" do
      @account.update!(synced_folders: %w[INBOX Sent Trash].to_json)
      first, second = mails_messages(:inbox_read), mails_messages(:inbox_unread)
      first.update!(uid: 11)
      second.update!(uid: 12)

      assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "move_to_folder", [ 11, 12 ], "INBOX", "Trash" ]) do
        @account.trash([ first, second ])
      end
      assert [ first, second ].all? { |message| message.reload.trashed? && message.folder == "Trash" && message.uid.nil? }
      assert_includes @account.messages.trashed, first

      assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "move_to_folder_by_message_id", nil, "Trash", "INBOX", first.message_id ]) do
        @account.restore([ first ])
      end
      assert_equal [ "INBOX", false ], [ first.reload.folder, first.trashed? ]
      assert_includes @account.messages.inbox, first
    end

    test "mail without a UID is trashed on the server by its Message-ID, a draft that was never there isn't" do
      message, draft = mails_messages(:inbox_read), mails_messages(:draft_message)
      { %w[INBOX Trash] => [ "move_to_folder_by_message_id", nil, "INBOX", "Trash", message.message_id ],
        %w[INBOX] => [ "delete_message_by_message_id", nil, "INBOX", message.message_id ] }.each do |folders, change|
        @account.update!(synced_folders: folders.to_json)
        [ message, draft ].each { |each| each.update!(folder: each.draft? ? "Drafts" : "INBOX", trashed: false, uid: nil) }

        assert_enqueued_jobs(1, only: ImapSyncJob) { @account.trash([ message, draft ]) }
        assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, *change ])
      end
    end

    test "mail deleted for good from the server's trash goes there too" do
      @account.update!(synced_folders: %w[INBOX Trash].to_json)
      synced, just_trashed = mails_messages(:inbox_read), mails_messages(:inbox_unread)
      synced.update!(folder: "Trash", trashed: true, uid: 40)
      just_trashed.update!(folder: "Trash", trashed: true, uid: nil)

      @account.delete_for_good([ synced, just_trashed ])

      assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "delete_message", [ 40 ], "Trash" ])
      assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "delete_message_by_message_id", nil, "Trash", just_trashed.message_id ])
      assert_not Mails::Message.exists?(synced.id)
      assert_not Mails::Message.exists?(just_trashed.id)
    end

    test "a server without a trash deletes trashed mail right away" do
      message = mails_messages(:inbox_read)
      message.update!(uid: 11)

      assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "delete_message", [ 11 ], "INBOX" ]) do
        @account.trash([ message ])
      end
      assert_equal [ "INBOX", true ], [ message.reload.folder, message.trashed? ]
    end

    test "people are known by the name they were written to with, else the one they sign with" do
      @account.record_contact("sender@example.com", "Sandy")
      @account.record_contact("reports@example.com")

      assert_equal({ "sender@example.com" => "Sandy", "reports@example.com" => "Reports Bot" },
        @account.names_for([ "Sender@example.com", "reports@example.com", "stranger@example.com" ]))
    end

    test "the people of a conversation are known by what is at hand: a contact's name, else how they sign in it, and the account's own" do
      @account.record_contact("reports@example.com", "Weekly Reports")
      conversation = [ mails_messages(:inbox_read), mails_messages(:inbox_unread), mails_messages(:sent_message) ]
      mails_messages(:sent_message).update!(from_name: nil, cc_addresses: [ "Reports@example.com", "stranger@example.com" ].to_json)

      assert_equal({ "testuser@example.com" => "Test User", "sender@example.com" => "Friendly Sender", "reports@example.com" => "Weekly Reports" },
        @account.names_in(conversation))
    end

    test "a name someone is written to with is remembered, and who has one keeps it" do
      @account.record_contact("ann@example.com", "Ann Lee")

      @account.remember_names(::Mails::Recipient.parse("Annie <ann@example.com>, Joe Bloggs <joe@example.com>, kim@example.com, Nobody <nobody>"))

      assert_equal({ "ann@example.com" => "Ann Lee", "joe@example.com" => "Joe Bloggs" }, @account.contacts.pluck(:email_address, :name).to_h)
    end

    test "names_for knows people who only appeared as named recipients in To or Cc, with latest sent_at winning" do
      @account.messages.create!(message_id: "<cc-old@example.com>", folder: "INBOX", from_address: "alice@example.com",
        to_addresses: [ @account.email_address ].to_json, cc_addresses: [ "ann@example.com", "bob@example.com" ].to_json,
        recipient_names: { "ann@example.com" => "Ann", "bob@example.com" => "Bob Stone" }, sent_at: 2.days.ago)
      @account.messages.create!(message_id: "<cc-new@example.com>", folder: "INBOX", from_address: "alice@example.com",
        to_addresses: [ "ann@example.com" ].to_json,
        recipient_names: { "ann@example.com" => "Ann Lee" }, sent_at: 1.day.ago)
      mails_messages(:other_inbox).update!(recipient_names: { "secret@example.com" => "Other Account" })

      assert_equal({ "ann@example.com" => "Ann Lee", "bob@example.com" => "Bob Stone" },
        @account.names_for([ "Ann@Example.com", "bob@example.com", "secret@example.com", "stranger@example.com" ]))
    end

    test "names_for prefers contact names over sender names over recipient names" do
      @account.record_contact("sender@example.com", "Sandy")
      @account.messages.create!(message_id: "<cc-prec@example.com>", folder: "INBOX", from_address: "alice@example.com",
        to_addresses: [ @account.email_address ].to_json,
        cc_addresses: [ "sender@example.com", "reports@example.com", "ann@example.com" ].to_json,
        recipient_names: { "sender@example.com" => "Sender From Cc", "reports@example.com" => "Reports From Cc", "ann@example.com" => "Ann Lee" },
        sent_at: 1.minute.from_now)

      assert_equal({ "sender@example.com" => "Sandy", "reports@example.com" => "Reports Bot", "ann@example.com" => "Ann Lee" },
        @account.names_for([ "sender@example.com", "reports@example.com", "ann@example.com" ]))
    end

    test "names_for handles mixed-case keys and malformed recipient_names safely" do
      mixed = @account.messages.create!(message_id: "<mixed@example.com>", folder: "INBOX", from_address: "alice@example.com", sent_at: 1.hour.ago)
      mixed.update_column(:recipient_names, { "Ann@Example.com" => "Ann Lee", "same@example.com" => "Same@Example.com" })
      broken = @account.messages.create!(message_id: "<broken@example.com>", folder: "INBOX", from_address: "alice@example.com", sent_at: 2.hours.ago)
      Message.where(id: broken.id).update_all("recipient_names = 'not json'")

      assert_equal({ "ann@example.com" => "Ann Lee" }, @account.names_for([ "ann@example.com", "same@example.com" ]))
    end

    test "names_in knows recipients from the conversation, respects precedence, and stays scoped to the conversation" do
      @account.record_contact("contact@example.com", "Contact Name")
      @account.messages.create!(message_id: "<outside@example.com>", folder: "INBOX", from_address: "alice@example.com",
        cc_addresses: [ "outside@example.com" ].to_json, recipient_names: { "outside@example.com" => "Outside Person" }, sent_at: 1.hour.ago)

      first = @account.messages.create!(message_id: "<conv-1@example.com>", folder: "INBOX", thread_id: "conv-names",
        from_address: "alice@example.com", from_name: "Alice",
        to_addresses: [ @account.email_address, "contact@example.com" ].to_json,
        cc_addresses: [ "ann@example.com", "bob@example.com" ].to_json,
        recipient_names: { @account.email_address => "Wrong Self", "contact@example.com" => "Wrong Contact", "ann@example.com" => "Ann", "bob@example.com" => "Bob From Cc" },
        sent_at: 2.hours.ago)
      second = @account.messages.create!(message_id: "<conv-2@example.com>", folder: "INBOX", thread_id: "conv-names",
        from_address: "bob@example.com", from_name: "Bob Real",
        to_addresses: [ "alice@example.com" ].to_json, cc_addresses: [ "ann@example.com", "Carol Ray <carol@example.com>" ].to_json,
        recipient_names: { "ann@example.com" => "Ann Lee" }, sent_at: 1.hour.ago)

      names = @account.names_in([ first, second ])

      assert_equal "Test User", names[@account.email_address]
      assert_equal "Contact Name", names["contact@example.com"]
      assert_equal "Bob Real", names["bob@example.com"]
      assert_equal "Alice", names["alice@example.com"]
      assert_equal "Ann Lee", names["ann@example.com"]
      assert_equal "Carol Ray", names["carol@example.com"]
      assert_not names.key?("outside@example.com")
    end

    test "of a message with a copy in the folder it goes to one stays, whichever comes first" do
      [ %w[INBOX Clients], %w[Clients INBOX], %w[INBOX Receipts], %w[INBOX Clients Receipts] ].each do |folders|
        copies = folders.map.with_index do |folder, n|
          @account.messages.create!(message_id: "twice@example.com", folder: folder, uid: 7000 + n, from_address: "a@example.com", sent_at: Time.current)
        end

        @account.move(copies, "Clients")

        left = @account.messages.where(message_id: "twice@example.com")
        assert_equal [ [ copies.first.id, "Clients" ] ], left.pluck(:id, :folder), folders.inspect
        left.destroy_all
      end
    end

    # Mail without a Message-ID is known by its UID, and every folder counts its own
    test "unarchiving takes along the archive's copy of a mail, not another mail with its Message-ID" do
      @account.update!(archive_folder: "Archive")
      mail = mails_messages(:inbox_read)
      mail.update!(archived: true, uid: 7)
      copy, other = [ mail.subject, "Something else" ].map.with_index do |subject, index|
        @account.messages.create!(message_id: mail.message_id, folder: "Archive", uid: 20 + index, subject: subject, from_address: mail.from_address, sent_at: mail.sent_at, to_addresses: "[]").tap do |message|
          # One folder has one mail with an ID, so they are tried one after the other
          @account.unarchive([ mail.reload, message ])
          mail.update!(archived: true)
        end
      end

      assert_not Mails::Message.exists?(copy.id)
      assert_equal "INBOX", other.reload.folder
      assert_equal "INBOX", mail.reload.folder
      assert_not_equal mail.message_id, other.message_id
    end

    test "different mails with the same Message-ID all stay when they are moved or trashed" do
      %w[Clients Trash].each do |target|
        [ [ "INBOX", target ], %w[INBOX Receipts] ].each do |folders|
          mails = folders.map.with_index do |folder, n|
            @account.messages.create!(message_id: "5@imap.example.com", folder: folder, uid: 5, subject: "Mail #{n}", trashed: folder == "Trash",
              from_address: "a@example.com", sent_at: n.days.ago)
          end

          target == "Trash" ? mails.reject(&:trashed?).each(&:move_to_trash!) : @account.move(mails, target)

          left = @account.messages.where(id: mails.map(&:id))
          assert_equal [ [ "Mail 0", target ], [ "Mail 1", target ] ], left.order(:subject).pluck(:subject, :folder), [ target, folders ].inspect
          assert_equal 2, left.distinct.count(:message_id)
          left.destroy_all
        end
      end
    end

    test "a draft takes the place of its earlier self in the trash and keeps its Message-ID" do
      @account.messages.create!(message_id: "<draft@example.com>", folder: "Trash", trashed: true, draft: true, subject: "Before", sent_at: 1.day.ago)
      draft = @account.messages.create!(message_id: "<draft@example.com>", folder: "Drafts", draft: true, subject: "After", sent_at: Time.current)

      draft.move_to_trash!

      assert_equal [ [ draft.id, "Trash" ] ], @account.messages.where(message_id: "<draft@example.com>").pluck(:id, :folder)
    end

    test "mail that gets an ID of its own is moved on the server by the one it has there" do
      @account.messages.create!(message_id: "twice@example.com", folder: "Clients", uid: 5, subject: "Another", from_address: "a@example.com", sent_at: 1.day.ago)
      moved = @account.messages.create!(message_id: "twice@example.com", folder: "INBOX", subject: "This one", from_address: "a@example.com", sent_at: Time.current)

      assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "move_to_folder_by_message_id", nil, "INBOX", "Clients", "twice@example.com" ]) do
        @account.move([ moved ], "Clients")
      end
    end
  end
end
