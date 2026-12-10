# frozen_string_literal: true

require "test_helper"

module Tools
  module Mails
    class BoardsControllerTest < ActionDispatch::IntegrationTest
      setup do
        @user = users(:one)
        @other = users(:two)
        @tool = tools(:my_mail)
        @account = mails_accounts(:primary)
        @account.update_column(:supports_keywords, false)
      end

      test "renders HTML board with all five columns and remembers board preference per user" do
        @tool.collaborators.create!(user: @other, role: "collaborator")
        sign_in_as @user

        get tool_mails_board_path(@tool)
        assert_response :success
        assert_select ".mail-board-column", count: 5
        assert_select ".mail-board-tab", count: 5
        assert_select ".mail-view-switch a[aria-current='page']", text: /Board/

        # Preference remembered for @user, not @other
        assert_equal "board", @tool.collaborators.find_by!(user: @user).mail_view
        assert_nil @tool.collaborators.find_by!(user: @other).mail_view

        # Visiting /tools/:id redirects to board
        get tool_path(@tool)
        assert_redirected_to tool_mails_board_path(@tool)

        # Plain GET on mail list (e.g. back arrow, folder, notification link) does NOT overwrite board preference
        get tool_mails_path(@tool)
        assert_response :success
        assert_equal "board", @tool.collaborators.find_by!(user: @user).mail_view

        get tool_mails_path(@tool, folder: "sent")
        assert_response :success
        assert_equal "board", @tool.collaborators.find_by!(user: @user).mail_view

        # Switching back to list via the view switcher (?view=list) remembers "list" and redirects cleanly
        get tool_mails_path(@tool, view: "list")
        assert_redirected_to tool_mails_path(@tool)
        assert_equal "list", @tool.collaborators.find_by!(user: @user).mail_view

        get tool_path(@tool)
        assert_redirected_to tool_mails_path(@tool)
      end

      test "board card menu omits Move to New for sent-only cards and offers it for archived inbox cards" do
        sent_only = @account.messages.create!(
          message_id: "<menu-sent-only@example.com>",
          thread_id: "thread-menu-sent-only",
          folder: "Sent",
          from_address: @account.email_address,
          subject: "Sent only menu test",
          sent_at: 1.hour.ago
        )
        @account.notes.create!(thread_key: sent_only.thread_key, user: @user, body: "", status: "waiting_on_other")

        archived = mails_messages(:archived_message)
        @account.notes.create!(thread_key: archived.thread_key, user: @user, body: "", status: "picked_up")

        sign_in_as @user
        get tool_mails_board_path(@tool)
        assert_response :success

        assert_select "#mail-board-card-#{sent_only.id} [role=menuitem]", text: "Move to New", count: 0
        assert_select "#mail-board-card-#{archived.id} [role=menuitem]", text: "Move to New", count: 1
      end

      test "searching mail list does not overwrite board preference" do
        sign_in_as @user
        get tool_mails_board_path(@tool)
        assert_equal "board", @tool.collaborators.find_by!(user: @user).mail_view

        get tool_mails_path(@tool, q: "Welcome")
        assert_response :success
        assert_equal "board", @tool.collaborators.find_by!(user: @user).mail_view
      end

      test "JSON API returns columns and conversations with read-only token without marking mail read" do
        unread = mails_messages(:inbox_unread)
        read = mails_messages(:inbox_read)
        @account.notes.create!(
          thread_key: read.thread_key,
          user: @user,
          body: "Working on weekly report",
          status: "picked_up",
          via: "Claude",
          agent: true
        )
        @account.labels.create!(thread_key: read.thread_key, name: "Reports")
        sent_only = @account.messages.create!(
          message_id: "<json-sent-only@example.com>",
          thread_id: "thread-json-sent-only",
          folder: "Sent",
          from_address: @account.email_address,
          subject: "Outbound only",
          sent_at: 30.minutes.ago
        )
        @account.notes.create!(thread_key: sent_only.thread_key, user: @user, body: "", status: "waiting_on_other")

        get tool_mails_board_path(@tool), headers: api_headers(@user, permission: "read"), as: :json
        assert_response :success

        body = response.parsed_body
        assert_equal @tool.id, body.dig("tool", "id")
        assert_equal false, body.dig("account", "archive_on_done")
        assert_equal ::Mails::Board::COLUMNS, body["columns"].map { |c| c["key"] }

        new_col = body["columns"].find { |c| c["key"] == "new" }
        assert_includes new_col["conversations"].map { |c| c["id"] }, unread.id
        assert_not unread.reload.read?, "GET JSON must not mark mail read"

        picked_col = body["columns"].find { |c| c["key"] == "picked_up" }
        conv = picked_col["conversations"].find { |c| c["thread_id"] == read.thread_id }
        assert_equal "picked_up", conv["status"]
        assert_equal true, conv["can_move_to_new"]
        assert_equal [ "Reports" ], conv["labels"]
        assert_equal "Working on weekly report", conv.dig("latest_note", "text")
        assert_equal "Claude for #{@user.first_name}", conv.dig("latest_note", "by")

        waiting_col = body["columns"].find { |c| c["key"] == "waiting_on_other" }
        sent_conv = waiting_col["conversations"].find { |c| c["thread_id"] == sent_only.thread_id }
        assert_equal false, sent_conv["can_move_to_new"]
        assert_nil sent_conv["latest_note"]
      end

      test "forbids user without tool access and returns 404 when mail account not configured" do
        get tool_mails_board_path(@tool), headers: api_headers(@other), as: :json
        assert_response :forbidden

        unconnected = Tool.create!(name: "Unconnected Mail", tool_type: tool_types(:mail), owner: @user)
        get tool_mails_board_path(unconnected), headers: api_headers(@user), as: :json
        assert_response :not_found
      end
    end
  end
end
