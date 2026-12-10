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
        assert_equal "Status: Picked up", body.dig("note", "body")
        assert_equal "picked_up", body.dig("note", "status")
        assert_equal "Claude for #{@user.first_name}", body.dig("note", "by")
        assert_equal "picked_up", @message.note_status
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
