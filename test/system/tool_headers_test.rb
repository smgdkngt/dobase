# frozen_string_literal: true

require "application_system_test_case"

# Every tool wears the same header: its name, one primary action, and the rest under ⋯
# (components/tool_topbar). What moved under ⋯ is still a click away, and its key still works.
class ToolHeadersTest < ApplicationSystemTestCase
  setup do
    sign_in_as users(:one)
  end

  test "a board adds a card from its header, and a column and its order from the menu" do
    tool = tools(:project_board)
    visit tool_board_path(tool)

    within(".tool-topbar") { click_on "Add card" }
    assert_selector "[data-board-target=addCardForm].active"

    choose_from_the_menu tool, "Add column"
    assert_selector "dialog[id^='add-column-modal'][open]"
    find("dialog[open] button", text: "Cancel").click
    assert_no_selector "dialog[open]"

    choose_from_the_menu tool, "Reorder"
    assert_current_path tool_board_path(tool, reorder: 1)
  end

  test "Add card skips a folded column, and opens one when all are folded" do
    tool = tools(:project_board)
    columns = tool.board.columns.order(:position).to_a
    visit tool_board_path(tool)
    wait_for_stimulus "board"

    find("[aria-label='Collapse #{columns.first.name} column']").click
    assert_selector "#board-column-#{columns.first.id}.collapsed"
    within(".tool-topbar") { click_on "Add card" }
    assert_selector "[data-board-target=addCardForm][data-column-id='#{columns.second.id}'].active"
    send_keys :escape

    columns.drop(1).each do |column|
      # The columns beside a folded one move, and a click before that is drawn can miss
      page.evaluate_async_script("requestAnimationFrame(() => requestAnimationFrame(arguments[0]))")
      find("[aria-label='Collapse #{column.name} column']").click
      assert_selector "#board-column-#{column.id}.collapsed"
    end
    within(".tool-topbar") { click_on "Add card" }
    assert_no_selector "#board-column-#{columns.first.id}.collapsed"
    assert_selector "[data-board-target=addCardForm][data-column-id='#{columns.first.id}'].active"
  end

  test "a board without columns has Add column as its primary" do
    tool = tools(:project_board)
    tool.board.columns.destroy_all
    visit tool_board_path(tool)

    within(".tool-topbar") { click_on "Add column" }
    assert_selector "dialog[id^='add-column-modal'][open]"
    assert_no_selector ".tool-topbar .btn-primary", text: "Add card"
  end

  test "a todo list adds a todo from its header, and a list and its order from the menu" do
    tool = tools(:my_todos)
    visit tool_todo_path(tool)

    within(".tool-topbar") { click_on "Add todo" }
    assert_selector "[data-todo-target=addItemForm].active"

    choose_from_the_menu tool, "Add list"
    assert_selector "dialog[id^='add-list-modal'][open]"
    find("dialog[open] button", text: "Cancel").click
    assert_no_selector "dialog[open]"

    choose_from_the_menu tool, "Reorder"
    assert_current_path tool_todo_path(tool, reorder: 1)
  end

  test "the documents switch their view and open their trash from the menu" do
    tool = tools(:my_docs)
    visit tool_docs_path(tool)

    assert_selector ".tool-topbar .btn-primary", text: "New document"
    choose_from_the_menu tool, "Grid view"
    assert_current_path tool_docs_path(tool, view: "grid")

    choose_from_the_menu tool, "List view"
    assert_current_path tool_docs_path(tool, view: "list")

    choose_from_the_menu tool, /\ATrash/
    assert_current_path tool_docs_trash_path(tool)
  end

  test "files make a folder, sort and switch their view from the menu, and n still makes a folder" do
    tool = tools(:my_files)
    visit tool_files_path(tool)

    assert_selector ".tool-topbar label.btn-primary", text: "Upload"
    choose_from_the_menu tool, "New folder"
    assert_selector "dialog[open]", text: "New Folder"
    send_keys :escape
    assert_no_selector "dialog[open]"

    choose_from_the_menu tool, "Sort by size"
    assert_current_path(/sort=size/)

    choose_from_the_menu tool, "Grid view"
    assert_current_path(/view=grid/)

    find("body").send_keys("n")
    assert_selector "dialog[open]", text: "New Folder"
  end

  test "a search in a header is a magnifier until it is used, and / opens it" do
    tool = tools(:my_files)
    visit tool_files_path(tool)

    assert_search_width :<, 40

    find("body").send_keys("/")
    assert_selector ".tool-topbar input[name=q]:focus"
    assert_search_width :>, 100

    find(".tool-topbar input[name=q]").send_keys("readme", :enter)
    assert_current_path(/q=readme/)
    assert_search_width :>, 100
  end

  test "mail composes from its header, and makes a folder, syncs and opens its settings from the menu" do
    tool = tools(:my_mail)
    visit tool_mails_path(tool)

    assert_selector ".mail-topbar .btn-primary", text: "Compose"
    choose_from_the_menu tool, "New Folder"
    assert_selector "dialog#create-folder-modal-#{tool.id}[open]"
    send_keys :escape
    assert_no_selector "dialog[open]"

    choose_from_the_menu tool, "Sync now"
    assert_selector ".sync-status[data-state=syncing]", visible: :all

    choose_from_the_menu tool, "Mailbox settings"
    assert_current_path edit_tool_path(tool, tab: "email")
  end

  test "the calendar adds an event from its header, and picks a week and syncs from the menu" do
    tool = tools(:my_calendar)
    visit tool_calendar_path(tool, week_start: "2030-01-07")
    wait_for_stimulus "calendar"

    within(".tool-topbar") { click_on "New event" }
    assert_selector "dialog#new-event-modal[open]"
    send_keys :escape
    assert_no_selector "dialog[open]"

    open_the_menu tool
    assert_selector ".context-menu [role=menuitem]", text: "Pick a week"
    find(".context-menu [role=menuitem]", text: "Sync now").click
    assert_selector ".sync-status[data-state=syncing]", text: "Syncing..."
  end

  test "a header's primary action is ink text, and Share in the menu opens who the tool is with" do
    tool = tools(:my_todos)
    visit tool_todo_path(tool)

    primary = find(".tool-topbar .btn-primary", text: "Add todo")
    look = page.evaluate_script("(() => { const s = getComputedStyle(arguments[0]); return [s.backgroundColor, s.fontWeight] })()", primary)
    assert_equal [ "rgba(0, 0, 0, 0)", "600" ], look
    assert_no_selector ".tool-topbar .tool-member-face"

    choose_from_the_menu tool, "Share"
    within("dialog#edit-tool-modal[open]") do
      assert_selector "[data-tabs-target='tab'][data-tab='collaborators'].active"
    end
  end

  private
    # The field grows and shrinks with a transition: measured once it has stopped
    def assert_search_width(operator, width)
      page.document.synchronize do
        measured = find(".tool-topbar .tool-topbar-search").native.size.width
        raise Capybara::ExpectationNotMet, "the search is #{measured} wide" unless measured.public_send(operator, width)
      end
    end

    def open_the_menu(tool)
      find("button[aria-label='More actions for #{tool.name}']").click
    end

    def choose_from_the_menu(tool, entry)
      open_the_menu(tool)
      find(".context-menu [role=menuitem]", text: entry).click
    end
end
