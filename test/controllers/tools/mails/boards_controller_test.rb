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
        assert_equal true, body.dig("account", "notes_panel")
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

      test "renders board with open conversation in side panel, marks unread read, and answers frame requests" do
        unread = mails_messages(:inbox_unread)
        sign_in_as @user

        # Full page with ?open= renders both the 5 columns (with selected card) and the panel
        get tool_mails_board_path(@tool, open: unread.id, folder: "inbox")
        assert_response :success
        assert_select ".mail-board-column", count: 5
        assert_select "#mail-board-card-#{unread.id}.selected[aria-current='true']"
        assert_select "#mail-board-card-#{unread.id} .mail-board-card-snippet", text: /Welcome/
        assert_select "#mail-board-card-#{unread.id}.unread", count: 0
        assert_select "#mail-board-card-#{unread.id} [data-unread-dot]", count: 0
        assert_select "turbo-frame#mail-content-#{@tool.id} .mail-subject", text: "Welcome to Dobase"
        assert_select "turbo-frame#mail-content-#{@tool.id} a[title='Close']"
        assert_select "turbo-frame#mail-content-#{@tool.id} a[aria-label='Back to board']"
        assert_select "turbo-frame#mail-content-#{@tool.id} .mail-board-status-trigger", text: /New/
        assert unread.reload.read?

        # Frame request with ?open= renders only the panel frame
        get tool_mails_board_path(@tool, open: unread.id, folder: "inbox"),
          headers: { "Turbo-Frame" => "mail-content-#{@tool.id}" }
        assert_response :success
        assert_select ".mail-board-column", count: 0
        assert_select "turbo-frame#mail-content-#{@tool.id} .mail-subject", text: "Welcome to Dobase"

        # Frame request without ?open= renders an empty panel frame (closing the panel)
        get tool_mails_board_path(@tool),
          headers: { "Turbo-Frame" => "mail-content-#{@tool.id}" }
        assert_response :success
        assert_select "turbo-frame#mail-content-#{@tool.id}"
        assert_select ".mail-detail-header", count: 0

        # Unknown ?open= renders the board cleanly without crashing
        get tool_mails_board_path(@tool, open: 999_999)
        assert_response :success
        assert_select ".mail-board-column", count: 5
        assert_select ".mail-detail-header", count: 0
      end

      test "panel actions keep the board on status/note/move/reply and close on archive/trash with undo" do
        unread = mails_messages(:inbox_unread)
        sign_in_as @user

        # Status change via board_move with open: stays on board with panel open
        post tool_mail_board_move_path(@tool, unread), params: { column: "picked_up", open: unread.id, folder: "inbox" }
        assert_redirected_to tool_mails_board_path(@tool, open: unread.id, folder: "inbox")

        # Note with status from board stays on board with panel open
        post tool_mail_notes_path(@tool, unread), params: { body: "On it", status: "waiting_on_us", from: "board", folder: "inbox" }
        assert_redirected_to tool_mails_board_path(@tool, open: unread.id, folder: "inbox")

        # Reply in panel frame renders compose with data-live-busy
        get new_tool_mail_path(@tool, reply_to: unread.id, folder: "inbox", from: "board", open: unread.id),
          headers: { "Turbo-Frame" => "mail-content-#{@tool.id}" }
        assert_response :success
        assert_select "turbo-frame#mail-content-#{@tool.id} form.compose[data-live-busy]"
        assert_select "form.compose [data-mail-board-close][data-turbo-frame='mail-content-#{@tool.id}']"

        # The same reply drawn as a whole page (a reload, a restored tile): closing visits the
        # board itself, so it is live again
        get new_tool_mail_path(@tool, reply_to: unread.id, folder: "inbox", from: "board", open: unread.id)
        assert_response :success
        assert_select "form.compose [data-mail-board-close]"
        assert_select "form.compose [data-mail-board-close]:not([data-turbo-frame='_top'])", count: 0
        assert_select "main[data-controller~='live']"

        # Archive from panel closes panel and offers board undo
        post tool_mail_archive_path(@tool, unread), params: { folder: "inbox", from: "board" }
        assert_redirected_to tool_mails_board_path(@tool)
        assert_equal "board", flash[:undo].dig("params", "from")

        # Undo returns to the board with the conversation reopened
        post tool_undo_path(@tool), params: flash[:undo]["params"]
        assert_redirected_to tool_mails_board_path(@tool, open: unread.id, folder: "inbox")
      end

      test "board cards hide the latest note snippet when notes_panel is disabled" do
        read = mails_messages(:inbox_read)
        @account.notes.create!(thread_key: read.thread_key, user: @user, body: "Board card secret context", status: "picked_up")
        sign_in_as @user

        get tool_mails_board_path(@tool)
        assert_response :success
        assert_select "#mail-board-card-#{read.id} .mail-board-card-note-text", text: "Board card secret context"

        @account.update!(notes_panel: false)
        get tool_mails_board_path(@tool)
        assert_response :success
        assert_select "#mail-board-column-#{@tool.id}-picked_up #mail-board-card-#{read.id}"
        assert_select "#mail-board-card-#{read.id} .mail-board-card-note", count: 0
        assert_select "#mail-board-card-#{read.id}", text: /Board card secret context/, count: 0
      end
    end
  end
end
