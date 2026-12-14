# frozen_string_literal: true

require "test_helper"

module Tools
  module Mails
    class BoardMovesControllerTest < ActionDispatch::IntegrationTest
      include ActiveJob::TestHelper

      setup do
        @user = users(:one)
        @other = users(:two)
        @tool = tools(:my_mail)
        @account = mails_accounts(:primary)
        @message = mails_messages(:inbox_unread)
        @headers = api_headers(@user, name: "Claude", agent: true)
      end

      test "JSON API moves a conversation to a status column, creates a note and syncs IMAP keywords" do
        assert_enqueued_with(job: ImapSyncJob) do
          post tool_mail_board_move_path(@tool, @message),
            params: { column: "picked_up" },
            headers: @headers, as: :json
        end

        assert_response :success
        body = response.parsed_body
        assert_equal @message.id, body["mail_id"]
        assert_equal "picked_up", body["column"]
        assert_equal "picked_up", body["status"]
        assert_equal false, body["archived"]
        assert_equal "", body.dig("note", "body")
        assert_equal "picked_up", body.dig("note", "status")
        assert_equal "Claude for #{@user.first_name}", body.dig("note", "by")
        assert_equal "picked_up", @message.note_status
        assert_nil flash[:undo]
        assert_nil flash[:notice]
      end

      test "moving preserves an existing text note on board and list, and renders status-only notes in reader locale" do
        @tool.collaborators.create!(user: @other, role: "collaborator")
        @other.update!(locale: "nl")
        @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "Important context", status: "picked_up", created_at: 5.minutes.ago)

        sign_in_as @user
        post tool_mail_board_move_path(@tool, @message), params: { column: "waiting_on_other" }
        assert_redirected_to tool_mails_board_path(@tool)

        # Board card keeps the text note
        get tool_mails_board_path(@tool)
        assert_response :success
        assert_select "#mail-board-card-#{@message.id} .mail-board-card-note-text", text: "Important context"

        # List item shows the updated status chip without a note preview line
        get tool_mails_path(@tool)
        assert_response :success
        assert_select "#conversation-#{@message.id} .mail-list-subject-trail .badge", text: "Waiting on other"
        assert_select "#conversation-#{@message.id}", text: /Important context/, count: 0

        # Dutch reader sees the status-only note rendered in Dutch
        sign_in_as @other
        get tool_mail_path(@tool, @message)
        assert_response :success
        assert_select ".mail-note", text: /#{Regexp.escape(@user.name)} zette de status op Wacht op ander/
      end

      test "moving an archived conversation to new unarchives inbox mail while leaving sent in sent" do
        @account.update!(archive_folder: "Archive", synced_folders: %w[INBOX Sent Archive].to_json)
        inbox_msg = mails_messages(:inbox_read)
        sent_msg = mails_messages(:sent_message)
        @account.archive([ inbox_msg ])
        @account.notes.create!(thread_key: inbox_msg.thread_key, user: @user, body: "", status: "done")

        assert inbox_msg.reload.archived?
        assert_not sent_msg.reload.archived?

        assert_enqueued_with(job: ImapSyncJob) do
          post tool_mail_board_move_path(@tool, inbox_msg),
            params: { column: "new" },
            headers: @headers, as: :json
        end

        assert_response :success
        assert_equal "new", response.parsed_body["column"]
        assert_nil response.parsed_body["status"]
        assert_not inbox_msg.reload.archived?, "Archived inbox message should be restored to inbox"
        assert_equal "INBOX", inbox_msg.folder
        assert_equal "Sent", sent_msg.reload.folder
        assert_not sent_msg.archived?
      end

      test "moving a server archive-folder message to new moves it to inbox" do
        @account.update!(archive_folder: "Archive", synced_folders: %w[INBOX Sent Archive].to_json)
        archive_msg = @account.messages.create!(
          message_id: "<server-archived@example.com>",
          thread_id: "thread-server-archived",
          folder: "Archive",
          from_address: "client@example.com",
          subject: "Archived on server",
          sent_at: 1.hour.ago
        )
        @account.notes.create!(thread_key: archive_msg.thread_key, user: @user, body: "", status: "picked_up")

        post tool_mail_board_move_path(@tool, archive_msg),
          params: { column: "new" },
          headers: @headers, as: :json

        assert_response :success
        assert_equal "INBOX", archive_msg.reload.folder
        assert_nil archive_msg.note_status
      end

      test "moving a sent-only or custom-folder conversation to new is rejected with 422 and translated alert" do
        sent_only = @account.messages.create!(
          message_id: "<sent-only-move@example.com>",
          thread_id: "thread-sent-only-move",
          folder: "Sent",
          from_address: @account.email_address,
          subject: "Outbound proposal",
          sent_at: 1.hour.ago
        )
        @account.notes.create!(thread_key: sent_only.thread_key, user: @user, body: "", status: "waiting_on_other")

        custom_only = @account.messages.create!(
          message_id: "<custom-only-move@example.com>",
          thread_id: "thread-custom-only-move",
          folder: "Clients",
          from_address: "client@example.com",
          subject: "Client thread",
          sent_at: 1.hour.ago
        )
        @account.notes.create!(thread_key: custom_only.thread_key, user: @user, body: "", status: "waiting_on_us")

        assert_no_difference -> { @account.notes.count } do
          post tool_mail_board_move_path(@tool, sent_only),
            params: { column: "new" },
            headers: @headers, as: :json
        end
        assert_response :unprocessable_entity
        assert_equal [ "Only conversations from the inbox or archive can be moved to New." ], response.parsed_body["errors"]
        assert_equal "not_in_inbox", response.parsed_body["error_code"]

        assert_no_difference -> { @account.notes.count } do
          post tool_mail_board_move_path(@tool, custom_only),
            params: { column: "new" },
            headers: @headers, as: :json
        end
        assert_response :unprocessable_entity

        # HTML request in Dutch gets translated alert
        @user.update!(locale: "nl")
        sign_in_as @user
        assert_no_difference -> { @account.notes.count } do
          post tool_mail_board_move_path(@tool, sent_only), params: { column: "new", tab: "waiting_on_other" }
        end
        assert_redirected_to tool_mails_board_path(@tool, column: "waiting_on_other")
        assert_equal "Alleen gesprekken uit de inbox of het archief kunnen naar Nieuw worden verplaatst.", flash[:alert]
      end

      test "moving to new clears status with a status none note" do
        @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "Picked up", status: "picked_up")

        post tool_mail_board_move_path(@tool, @message),
          params: { column: "new" },
          headers: @headers, as: :json

        assert_response :success
        body = response.parsed_body
        assert_equal "new", body["column"]
        assert_nil body["status"]
        assert_equal "none", body.dig("note", "status")
        assert_nil @message.note_status
      end

      test "moving to done archives the conversation only when archive_on_done is enabled" do
        assert_not @account.archive_on_done?

        post tool_mail_board_move_path(@tool, @message),
          params: { column: "done" },
          headers: @headers, as: :json

        assert_response :success
        assert_equal false, response.parsed_body["archived"]
        assert_not @message.reload.archived?

        # Enable archive_on_done and move another conversation to done
        @account.update!(archive_on_done: true)
        other_msg = mails_messages(:inbox_read)
        sent_reply = mails_messages(:sent_message)

        assert_difference -> { Event.where(kind: "mail.archived").count }, 1 do
          post tool_mail_board_move_path(@tool, other_msg),
            params: { column: "done" },
            headers: @headers, as: :json
        end

        assert_response :success
        assert_equal true, response.parsed_body["archived"]
        assert other_msg.reload.archived?, "Inbox message should be archived"
        assert_not sent_reply.reload.archived?, "Sent copy should stay in Sent"
      end

      test "moving to done with archive_on_done enqueues keyword update on INBOX UID before moving to archive folder" do
        @account.update!(archive_on_done: true, archive_folder: "Archive", synced_folders: %w[INBOX Sent Archive].to_json)
        inbox_msg = mails_messages(:inbox_read)
        sent_msg = mails_messages(:sent_message)
        clear_enqueued_jobs

        assert_enqueued_jobs 2, only: ImapSyncJob do
          post tool_mail_board_move_path(@tool, inbox_msg),
            params: { column: "done" },
            headers: @headers, as: :json
        end

        assert_response :success
        assert inbox_msg.reload.archived?

        imap_jobs = enqueued_jobs
          .select { |job| job["job_class"] == "ImapSyncJob" }
          .map { |job| ActiveJob::Arguments.deserialize(job["arguments"]) }
        assert_equal %w[update_thread_keywords move_to_folder], imap_jobs.map(&:second)

        expected_targets = {
          "INBOX" => { "uids" => [ inbox_msg.uid ], "message_ids" => [] },
          "Sent" => { "uids" => [ sent_msg.uid ], "message_ids" => [] }
        }
        assert_equal [ @account.id, "update_thread_keywords", nil, nil, expected_targets, [ "$Klaar" ], [] ], imap_jobs[0]
        assert_equal [ @account.id, "move_to_folder", [ inbox_msg.uid ], "INBOX", "Archive" ], imap_jobs[1]
      end

      test "read-only token and users without access are forbidden" do
        post tool_mail_board_move_path(@tool, @message),
          params: { column: "picked_up" },
          headers: api_headers(@user, permission: "read"), as: :json
        assert_response :forbidden

        post tool_mail_board_move_path(@tool, @message),
          params: { column: "picked_up" },
          headers: api_headers(@other), as: :json
        assert_response :forbidden
      end

      test "rejects invalid column and drafts with 422" do
        post tool_mail_board_move_path(@tool, @message),
          params: { column: "bogus" },
          headers: @headers, as: :json
        assert_response :unprocessable_entity
        assert_equal [ "Invalid column" ], response.parsed_body["errors"]

        draft = mails_messages(:draft_message)
        post tool_mail_board_move_path(@tool, draft),
          params: { column: "picked_up" },
          headers: @headers, as: :json
        assert_response :unprocessable_entity
      end

      test "HTML move redirects back to the board and preserves tab" do
        sign_in_as @user

        post tool_mail_board_move_path(@tool, @message), params: { column: "waiting_on_us", tab: "new" }
        assert_redirected_to tool_mails_board_path(@tool, column: "new")
        assert_equal "waiting_on_us", @message.note_status
      end

      test "HTML and browser JSON moves to done with archive_on_done offer Undo and roll back atomically on failure" do
        @account.update!(archive_on_done: true)
        sign_in_as @user

        # HTML move offers notice + Undo
        post tool_mail_board_move_path(@tool, @message), params: { column: "done", tab: "new" }
        assert_redirected_to tool_mails_board_path(@tool, column: "new")
        assert_equal "Email archived.", flash[:notice]
        assert_equal tool_undo_path(@tool), flash[:undo]["url"]
        assert @message.reload.archived?

        # Clicking Undo restores the archived message and clears its status back to New
        post tool_undo_path(@tool), params: { undo: flash[:undo].dig("params", "undo") }
        assert_not @message.reload.archived?
        assert_nil @message.note_status
        assert_equal "none", @message.notes.last.status
        columns = ::Mails::Board.new(@account).columns.index_by(&:key)
        assert_includes columns["new"].conversations.map { |c| c[:thread_id] }, @message.thread_id
        assert_not_includes columns["done"].conversations.map { |c| c[:thread_id] }, @message.thread_id

        # Moving from an active status column (picked_up) to done and clicking Undo restores that column
        @account.notes.create!(thread_key: @message.thread_key, user: @user, body: "Working on it", status: "picked_up")
        post tool_mail_board_move_path(@tool, @message), params: { column: "done" }
        assert @message.reload.archived?
        assert_equal "done", @message.note_status

        post tool_undo_path(@tool), params: { undo: flash[:undo].dig("params", "undo") }
        assert_not @message.reload.archived?
        assert_equal "picked_up", @message.note_status
        columns = ::Mails::Board.new(@account).columns.index_by(&:key)
        assert_includes columns["picked_up"].conversations.map { |c| c[:thread_id] }, @message.thread_id
        assert_not_includes columns["done"].conversations.map { |c| c[:thread_id] }, @message.thread_id

        # Browser JSON move (drag-and-drop) sets localized flash + Undo for the next visit
        @user.update!(locale: "nl")
        post tool_mail_board_move_path(@tool, @message), params: { column: "done" }, as: :json
        assert_response :success
        assert_equal true, response.parsed_body["archived"]
        assert_equal "E-mail gearchiveerd.", flash[:notice]
        assert_equal tool_undo_path(@tool), flash[:undo]["url"]

        # Transaction rollback: if archiving fails after note creation, both roll back and no IMAP job is enqueued
        other_msg = mails_messages(:starred_message)
        assert_not other_msg.archived?
        assert_no_enqueued_jobs only: ImapSyncJob do
          assert_raises(ActiveRecord::RecordInvalid) do
            ActiveRecord::Base.transaction do
              @account.notes.create!(thread_key: other_msg.thread_key, user: @user, body: "", status: "done")
              @account.archive([ other_msg ])
              @account.notes.create!(thread_key: other_msg.thread_key, user: @user, body: "", status: nil)
            end
          end
        end
        assert_not other_msg.reload.archived?
        assert_nil other_msg.note_status
      end

      test "account settings update persists archive_on_done" do
        sign_in_as @user
        assert_not @account.archive_on_done?

        patch tool_mails_account_path(@tool), params: { mails_account: { archive_on_done: "1" } }
        assert_redirected_to tool_mails_path(@tool)
        assert @account.reload.archive_on_done?
      end
    end
  end
end
