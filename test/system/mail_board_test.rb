# frozen_string_literal: true

require "application_system_test_case"

class MailBoardTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @tool = tools(:my_mail)
    @account = mails_accounts(:primary)
    @account.update_column(:supports_keywords, false)
    sign_in_as @user
  end

  test "switching between list and board remembers the view and dragging sets status shown in list" do
    unread = mails_messages(:inbox_unread)

    visit tool_mails_path(@tool)
    wait_for_turbo

    within(".mail-view-switch") { click_on "Board" }
    assert_selector ".mail-board-column", count: 5
    assert_selector "#mail-board-column-#{@tool.id}-new #mail-board-card-#{unread.id}", text: "Welcome to Dobase"
    wait_for_stimulus "sortable", "#mail-board-column-#{@tool.id}-new"
    wait_for_stimulus "sortable", "#mail-board-column-#{@tool.id}-picked_up"
    wait_for_stimulus "mail-board"

    # Drag from New to Picked up
    dragged = find("#mail-board-card-#{unread.id}").native
    target = find("#mail-board-column-#{@tool.id}-picked_up").native
    page.driver.browser.action.click_and_hold(dragged).move_by(10, 0).move_by(20, 0).move_to(target, 0, 10).move_by(5, 0).release.perform

    assert_db_change -> { unread.note_status == "picked_up" }
    assert_selector "#mail-board-column-#{@tool.id}-picked_up #mail-board-card-#{unread.id}"

    # Visiting the tool remembers the board view
    visit tool_path(@tool)
    assert_current_path tool_mails_board_path(@tool)
    assert_selector "#mail-board-column-#{@tool.id}-picked_up #mail-board-card-#{unread.id}"

    # Switching back to List shows the status chip on the conversation
    within(".mail-view-switch") { click_on "List" }
    assert_current_path tool_mails_path(@tool)
    within("#conversation-#{unread.id}") do
      assert_selector ".mail-list-note .badge", text: "Picked up"
    end
  end

  test "moving a conversation with Shift and arrow keys updates status and clearing via New removes status" do
    unread = mails_messages(:inbox_unread)

    visit tool_mails_board_path(@tool)
    wait_for_turbo
    wait_for_stimulus "arrow-keys"
    wait_for_stimulus "mail-board"
    wait_for_stimulus "sortable", "#mail-board-column-#{@tool.id}-new"

    page.execute_script("document.querySelector(arguments[0]).focus()", "#mail-board-card-#{unread.id}")
    page.send_keys([ :shift, :arrow_right ])

    assert_db_change -> { unread.note_status == "picked_up" }
    assert_selector "#mail-board-column-#{@tool.id}-picked_up #mail-board-card-#{unread.id}"

    # Move back to New with Shift+ArrowLeft -> clears status
    page.execute_script("document.querySelector(arguments[0]).focus()", "#mail-board-card-#{unread.id}")
    page.send_keys([ :shift, :arrow_left ])

    assert_db_change -> { unread.note_status.nil? }
    assert_selector "#mail-board-column-#{@tool.id}-new #mail-board-card-#{unread.id}"
  end

  test "opening a card opens the conversation with a back link to the board" do
    unread = mails_messages(:inbox_unread)

    visit tool_mails_board_path(@tool)
    wait_for_turbo
    wait_for_stimulus "mail-board"

    find("#mail-board-card-#{unread.id}").click
    assert_selector ".mail-subject", text: "Welcome to Dobase"
    assert_selector "a[aria-label='Back to board']"

    find("a[aria-label='Back to board']").click
    assert_current_path tool_mails_board_path(@tool)
    assert_selector ".mail-board-column", count: 5
  end

  test "on a phone the board shows column tabs and moves conversations via the Move to menu" do
    unread = mails_messages(:inbox_unread)
    page.current_window.resize_to(390, 844)

    visit tool_mails_board_path(@tool)
    wait_for_turbo
    wait_for_stimulus "mail-board"

    assert_selector ".mail-board-tabs .mail-board-tab", count: 5
    assert_selector "#mail-board-panel-#{@tool.id}-new[data-active='true']", visible: true
    assert_no_selector "#mail-board-panel-#{@tool.id}-picked_up", visible: true
    assert_selector "#mail-board-card-#{unread.id}", text: "Welcome to Dobase"

    # Open the card's action menu and move to Waiting on us
    find("#mail-board-card-#{unread.id} .mail-board-card-menu-btn").click
    find("[role=menuitem]", text: "Move to Waiting on us").click

    assert_db_change -> { unread.note_status == "waiting_on_us" }
    # The board draws itself again with the card in its new column
    assert_no_selector "#mail-board-panel-#{@tool.id}-new #mail-board-card-#{unread.id}", visible: :all

    # Switch to Waiting on us tab and verify the conversation is there
    find(".mail-board-tab[data-column='waiting_on_us']").click
    assert_selector "#mail-board-panel-#{@tool.id}-waiting_on_us[data-active='true']", visible: true
    assert_selector "#mail-board-panel-#{@tool.id}-waiting_on_us #mail-board-card-#{unread.id}", text: "Welcome to Dobase"
  end

  test "dragging a sent-only card to New reverts it with an alert, and moving preserves an existing note" do
    unread = mails_messages(:inbox_unread)
    @account.notes.create!(thread_key: unread.thread_key, user: @user, body: "Waiting on design feedback", status: "picked_up")

    sent_only = @account.messages.create!(
      message_id: "<system-sent-only@example.com>",
      thread_id: "thread-system-sent-only",
      folder: "Sent",
      from_address: @account.email_address,
      from_name: "Test User",
      subject: "Sent only proposal",
      sent_at: 1.hour.ago
    )
    @account.notes.create!(thread_key: sent_only.thread_key, user: @user, body: "", status: "waiting_on_other")

    visit tool_mails_board_path(@tool)
    wait_for_turbo
    wait_for_stimulus "mail-board"
    wait_for_stimulus "sortable", "#mail-board-column-#{@tool.id}-new"
    wait_for_stimulus "sortable", "#mail-board-column-#{@tool.id}-picked_up"
    wait_for_stimulus "sortable", "#mail-board-column-#{@tool.id}-waiting_on_us"
    wait_for_stimulus "sortable", "#mail-board-column-#{@tool.id}-waiting_on_other"

    # Drag picked_up card with note to waiting_on_us -> preserves text note on card and shows status-only entry in conversation
    dragged = find("#mail-board-card-#{unread.id}").native
    target = find("#mail-board-column-#{@tool.id}-waiting_on_us").native
    page.driver.browser.action.click_and_hold(dragged).move_by(10, 0).move_by(20, 0).move_to(target, 0, 10).move_by(5, 0).release.perform

    assert_db_change -> { unread.note_status == "waiting_on_us" }
    assert_selector "#mail-board-column-#{@tool.id}-waiting_on_us #mail-board-card-#{unread.id} .mail-board-card-note-text", text: "Waiting on design feedback"

    # Drag sent-only card to New -> rejected, card returns to waiting_on_other, alert shown
    sent_card = find("#mail-board-card-#{sent_only.id}").native
    new_col = find("#mail-board-column-#{@tool.id}-new").native
    page.driver.browser.action.click_and_hold(sent_card).move_by(-10, 0).move_by(-20, 0).move_to(new_col, 0, 10).move_by(-5, 0).release.perform

    assert_selector ".flash-alert", text: "Only conversations from the inbox or archive can be moved to New."
    assert_selector "#mail-board-column-#{@tool.id}-waiting_on_other #mail-board-card-#{sent_only.id}"
    assert_equal "waiting_on_other", sent_only.note_status

    # Open the moved card and verify the status-only note renders in the notes panel
    find("#mail-board-card-#{unread.id}").click
    assert_selector ".mail-note", text: /#{@user.name} set the status to\s+Waiting on us/
  end
end
