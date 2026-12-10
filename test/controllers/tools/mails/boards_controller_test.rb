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

        # Switching back to list remembers "list"
        get tool_mails_path(@tool)
        assert_response :success
        assert_equal "list", @tool.collaborators.find_by!(user: @user).mail_view

        get tool_path(@tool)
        assert_redirected_to tool_mails_path(@tool)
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
        assert_equal [ "Reports" ], conv["labels"]
        assert_equal "Working on weekly report", conv.dig("latest_note", "text")
        assert_equal "Claude for #{@user.first_name}", conv.dig("latest_note", "by")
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
