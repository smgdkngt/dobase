# frozen_string_literal: true

require "test_helper"

module Tools
  module Mails
    class BulkActionsControllerTest < ActionDispatch::IntegrationTest
      setup do
        sign_in_as users(:one)
        @tool = tools(:my_mail)
        @msg1 = mails_messages(:inbox_unread)
        @msg2 = mails_messages(:inbox_read)
      end

      test "bulk archive" do
        post tool_bulk_path(@tool), params: { message_ids: [ @msg1.id, @msg2.id ], action_type: "archive" }
        assert @msg1.reload.archived
        assert @msg2.reload.archived
      end

      test "bulk unarchive uses the count in its HTML notice" do
        @msg1.update!(archived: true)
        @msg2.update!(archived: true)

        post tool_bulk_path(@tool), params: { message_ids: [ @msg1.id ], action_type: "unarchive" }
        assert_not @msg1.reload.archived
        assert_equal "1 email unarchived.", flash[:notice]

        @msg1.update!(archived: true)
        post tool_bulk_path(@tool), params: { message_ids: [ @msg1.id, @msg2.id ], action_type: "unarchive" }
        assert_not @msg1.reload.archived
        assert_not @msg2.reload.archived
        assert_equal "2 emails unarchived.", flash[:notice]
      end

      test "bulk trash" do
        post tool_bulk_path(@tool), params: { message_ids: [ @msg1.id, @msg2.id ], action_type: "trash" }
        assert @msg1.reload.trashed
        assert @msg2.reload.trashed
        assert_not_nil @msg1.trashed_at
      end

      test "bulk restore takes messages out of trash" do
        trashed = mails_messages(:trashed_message)
        trashed.update_column(:trashed_at, 1.day.ago)

        assert_no_enqueued_jobs do
          post tool_bulk_path(@tool), params: { message_ids: [ trashed.id, @msg1.id ], action_type: "restore" }
        end

        assert_not trashed.reload.trashed
        assert_nil trashed.trashed_at
        assert_equal "1 email restored.", flash[:notice]
      end

      test "bulk archive, trash, restore and delete act on whole conversations" do
        older, newer = create_mail_thread

        post tool_bulk_path(@tool), params: { message_ids: [ newer.id ], action_type: "archive", folder: "inbox" }
        assert older.reload.archived?
        assert_equal "2 emails archived.", flash[:notice]

        [ older, newer ].each { |message| message.update!(archived: false) }
        post tool_bulk_path(@tool), params: { message_ids: [ newer.id ], action_type: "trash", folder: "inbox" }
        assert older.reload.trashed?
        assert_equal "2 emails moved to trash.", flash[:notice]

        post tool_bulk_path(@tool), params: { message_ids: [ newer.id ], action_type: "restore", folder: "trash" }
        assert_not older.reload.trashed?

        [ older, newer ].each { |message| message.update!(trashed: true) }
        assert_difference "::Mails::Message.count", -2 do
          post tool_bulk_path(@tool), params: { message_ids: [ newer.id ], action_type: "delete", folder: "trash" }
        end
      end

      test "bulk mark read, mark unread and move act on whole conversations in the folder" do
        older, newer = create_mail_thread
        elsewhere = mails_accounts(:primary).messages.create!(message_id: "<lunch-203@example.com>", folder: "Receipts", uid: 203,
          subject: "Lunch?", from_address: "ann@example.com", to_addresses: "[]", sent_at: 3.hours.ago, thread_id: "thread-lunch")

        assert_enqueued_jobs 1, only: ImapSyncJob do
          post tool_bulk_path(@tool), params: { message_ids: [ newer.id ], action_type: "mark_read", folder: "inbox" }
        end
        assert older.reload.read?
        assert_not elsewhere.reload.read?
        assert_equal "2 emails marked as read.", flash[:notice]

        post tool_bulk_path(@tool), params: { message_ids: [ newer.id ], action_type: "mark_unread", folder: "inbox" }
        assert_not older.reload.read?
        assert_equal "2 emails marked as unread.", flash[:notice]

        mails_accounts(:primary).update!(synced_folders: [ "INBOX", "Sent", "Receipts", "Projecten &- co" ].to_json)
        assert_enqueued_jobs 1, only: ImapSyncJob do
          post tool_bulk_path(@tool), params: { message_ids: [ newer.id ], action_type: "move_to_folder", target_folder: "Projecten &- co", folder: "inbox" }
        end
        assert_equal "Projecten &- co", older.reload.folder
        assert_equal "Receipts", elsewhere.reload.folder
        assert_equal "2 emails moved to Projecten & co.", flash[:notice]
      end

      test "bulk move_to_folder leaves mail where it is when the server doesn't have the folder" do
        assert_no_enqueued_jobs only: ImapSyncJob do
          post tool_bulk_path(@tool), params: { message_ids: [ @msg1.id ], action_type: "move_to_folder", target_folder: "Projects" }
        end

        assert_equal "INBOX", @msg1.reload.folder
        assert_equal "Invalid folder name.", flash[:notice]
      end

      test "bulk mark_read" do
        post tool_bulk_path(@tool), params: { message_ids: [ @msg1.id ], action_type: "mark_read" }
        assert @msg1.reload.read
      end

      test "bulk mark_unread" do
        post tool_bulk_path(@tool), params: { message_ids: [ @msg2.id ], action_type: "mark_unread" }
        assert_not @msg2.reload.read
      end

      test "bulk move_to_folder" do
        post tool_bulk_path(@tool), params: { message_ids: [ @msg1.id, @msg2.id ], action_type: "move_to_folder", target_folder: "Receipts" }
        assert_equal "Receipts", @msg1.reload.folder
        assert_equal "Receipts", @msg2.reload.folder
      end

      test "bulk delete permanently removes trashed messages" do
        trashed = mails_messages(:trashed_message)
        assert_difference "::Mails::Message.count", -1 do
          post tool_bulk_path(@tool), params: { message_ids: [ trashed.id ], action_type: "delete" }
        end
      end

      test "empty message_ids does nothing" do
        post tool_bulk_path(@tool), params: { message_ids: [], action_type: "archive" }
        assert_redirected_to tool_mails_path(@tool)
      end

      test "acts on up to the maximum number of messages" do
        ids = [ @msg1.id, *unknown_ids(BulkActionsController::MAX_MESSAGES - 1) ]

        assert_enqueued_jobs 1, only: ImapSyncJob do
          post tool_bulk_path(@tool), params: { message_ids: ids, action_type: "archive" }
        end

        assert @msg1.reload.archived
      end

      test "refuses more than the maximum number of messages" do
        ids = [ @msg1.id, *unknown_ids(BulkActionsController::MAX_MESSAGES) ]

        assert_no_enqueued_jobs do
          post tool_bulk_path(@tool), params: { message_ids: ids, action_type: "archive" }
        end

        assert_redirected_to tool_mails_path(@tool)
        assert_equal "Select up to #{BulkActionsController::MAX_MESSAGES} emails at a time.", flash[:alert]
        assert_not @msg1.reload.archived
      end

      test "select_all enqueues MailBulkActionJob for a whole folder with max_id cutoff and offers undo" do
        max_id = mails_accounts(:primary).messages_in("inbox").maximum(:id)

        assert_enqueued_with(job: MailBulkActionJob, args: [
          mails_accounts(:primary).id, "archive",
          { folder: "inbox", query: nil, in_folder: nil, target_folder: nil, user_id: users(:one).id, access_token_id: nil, time_zone: Time.zone.name, max_id: max_id }
        ]) do
          post tool_bulk_path(@tool), params: { select_all: "1", folder: "inbox", action_type: "archive" }
        end

        assert_redirected_to tool_mails_path(@tool)
        assert_equal "Updating 3 emails in the background.", flash[:notice]
        assert flash[:undo].is_a?(Hash)

        # Mail arriving after the click is left alone when the job runs
        arrived_later = mails_accounts(:primary).messages.create!(
          message_id: "<arrived-later@example.com>",
          folder: "INBOX",
          subject: "Just arrived",
          from_address: "late@example.com",
          sent_at: Time.current
        )
        perform_enqueued_jobs only: MailBulkActionJob
        assert @msg1.reload.archived?
        assert @msg2.reload.archived?
        assert_not arrived_later.reload.archived?

        # Clicking Undo restores the archived emails
        post flash[:undo]["url"], params: flash[:undo]["params"]
        assert_not @msg1.reload.archived?
        assert_not @msg2.reload.archived?
      end

      test "select_all enqueues MailBulkActionJob for a search query including conversation messages" do
        older, newer = create_mail_thread
        older.update!(from_address: "thread-search@example.com")
        newer.update!(from_address: "other-reply@example.com")

        assert_enqueued_with(job: MailBulkActionJob, args: [
          mails_accounts(:primary).id, "trash",
          { folder: nil, query: "from:thread-search@example.com", in_folder: "all", target_folder: nil, user_id: users(:one).id, access_token_id: nil, time_zone: Time.zone.name, max_id: [ older.id, newer.id ].max }
        ]) do
          post tool_bulk_path(@tool), params: { select_all: "1", folder: "all", in: "all", q: "from:thread-search@example.com", action_type: "trash" }
        end

        assert_redirected_to tool_mails_path(@tool)
        assert_equal "Updating 2 emails in the background.", flash[:notice]
        assert flash[:undo].is_a?(Hash)
      end

      test "select_all offers undo for trash, junk, not_junk and move_to_folder, and says no undo when over the 1,800-byte cap" do
        account = mails_accounts(:primary)
        account.update!(synced_folders: %w[INBOX Sent Receipts Junk Trash].to_json)

        post tool_bulk_path(@tool), params: { select_all: "1", folder: "inbox", action_type: "move_to_folder", target_folder: "Receipts" }
        assert flash[:undo].is_a?(Hash)
        perform_enqueued_jobs only: MailBulkActionJob
        assert_equal "Receipts", @msg1.reload.folder

        post flash[:undo]["url"], params: flash[:undo]["params"]
        assert_equal "INBOX", @msg1.reload.folder

        post tool_bulk_path(@tool), params: { select_all: "1", folder: "inbox", action_type: "junk" }
        assert flash[:undo].is_a?(Hash)
        perform_enqueued_jobs only: MailBulkActionJob
        assert_equal ::Mails::Account::JUNK, @msg1.reload.folder

        post flash[:undo]["url"], params: flash[:undo]["params"]
        assert_equal "INBOX", @msg1.reload.folder

        # Exceed the 1,800-byte token cap
        stub_const(::Mails::Undo, :LONGEST, 10) do
          post tool_bulk_path(@tool), params: { select_all: "1", folder: "inbox", action_type: "archive" }
        end
        assert_nil flash[:undo]
        assert_equal "Updating 3 emails in the background (no undo).", flash[:notice]
      end

      test "select_all refuses folder all without a search query" do
        assert_no_enqueued_jobs only: MailBulkActionJob do
          post tool_bulk_path(@tool), params: { select_all: "1", folder: "all", action_type: "archive" }
        end

        assert_redirected_to tool_mails_path(@tool)
        assert_equal "Specify a folder or search query.", flash[:alert]
      end

      test "select_all does not enqueue a job when nothing matches" do
        assert_no_enqueued_jobs only: MailBulkActionJob do
          post tool_bulk_path(@tool), params: { select_all: "1", folder: "all", q: "from:nobody-here@example.com", action_type: "archive" }
        end

        assert_redirected_to tool_mails_path(@tool)
        assert_equal "No matching emails.", flash[:notice]
      end

      test "select-all banner counts all messages acted on including conversation replies" do
        get tool_mails_path(@tool, folder: "inbox")
        assert_response :success
        assert_select ".mail-bulk-banner", 0

        # 31 conversations: one has 2 messages in Inbox (total 35 messages across 34 conversations)
        30.times do |i|
          mails_accounts(:primary).messages.create!(
            message_id: "<page-overflow-#{i}@example.com>",
            folder: "INBOX",
            subject: "Overflow #{i}",
            from_address: "overflow@example.com",
            sent_at: (i + 1).minutes.ago
          )
        end
        mails_accounts(:primary).messages.create!(
          message_id: "<page-overflow-thread-1@example.com>",
          thread_id: "overflow-pair",
          folder: "INBOX",
          subject: "Pair",
          from_address: "overflow@example.com",
          sent_at: 35.minutes.ago
        )
        mails_accounts(:primary).messages.create!(
          message_id: "<page-overflow-thread-2@example.com>",
          thread_id: "overflow-pair",
          folder: "INBOX",
          subject: "Re: Pair",
          from_address: "reply-partner@example.com",
          sent_at: 34.minutes.ago
        )

        get tool_mails_path(@tool, folder: "inbox")
        assert_response :success
        assert_select ".mail-bulk-banner", 1
        assert_select ".mail-bulk-banner", text: /All 30 on this page are selected/
        assert_select ".mail-bulk-banner", text: /Select all 35 messages in Inbox/

        # Search matching overflow@example.com matches 31 threads, and expands overflow-pair to include its reply (32 messages)
        get tool_mails_path(@tool, q: "from:overflow@example.com")
        assert_response :success
        assert_select ".mail-bulk-banner", text: /Select all 32 messages matching this search/
      end

      test "select-all renders confirmation prompts for delete forever and trash without server_trash" do
        account = mails_accounts(:primary)
        account.update!(synced_folders: %w[INBOX Sent].to_json)

        31.times do |i|
          account.messages.create!(
            message_id: "<confirm-inbox-#{i}@example.com>",
            folder: "INBOX",
            subject: "Inbox #{i}",
            from_address: "a@example.com",
            sent_at: (i + 1).minutes.ago
          )
          account.messages.create!(
            message_id: "<confirm-trash-#{i}@example.com>",
            folder: "INBOX",
            trashed: true,
            subject: "Trash #{i}",
            from_address: "a@example.com",
            sent_at: (i + 1).minutes.ago
          )
        end

        # Trash folder: Delete forever has a select-all confirm prompt naming the count (32 = 31 + fixture)
        get tool_mails_path(@tool, folder: "trash")
        assert_response :success
        assert_select "button[name=action_type][value=delete][data-select-all-confirm=?][data-select-all-confirm-button='Delete forever']",
          "Permanently delete 32 messages? This cannot be undone."

        # Inbox without server_trash?: Trash button has a select-all confirm prompt naming the count (34 = 31 + 3 fixtures)
        get tool_mails_path(@tool, folder: "inbox")
        assert_response :success
        assert_select "button[name=action_type][value=trash][data-select-all-confirm=?]",
          "Delete 34 messages from the mail server? This server has no trash folder."

        # Inbox WITH server_trash?: Trash button needs no confirm prompt
        account.update!(synced_folders: %w[INBOX Sent Trash].to_json)
        get tool_mails_path(@tool, folder: "inbox")
        assert_response :success
        assert_select "button[name=action_type][value=trash][data-select-all-confirm]", 0
      end

      private

      def unknown_ids(count)
        first = ::Mails::Message.maximum(:id) + 1
        (first...first + count).to_a
      end
    end
  end
end
