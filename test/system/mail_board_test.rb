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

    # Switch to Waiting on us tab and verify the conversation is there
    find(".mail-board-tab[data-column='waiting_on_us']").click
    assert_selector "#mail-board-panel-#{@tool.id}-waiting_on_us[data-active='true']", visible: true
    assert_selector "#mail-board-panel-#{@tool.id}-waiting_on_us #mail-board-card-#{unread.id}", text: "Welcome to Dobase"
  end
end
