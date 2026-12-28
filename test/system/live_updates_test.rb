# frozen_string_literal: true

require "application_system_test_case"
require "net/http"

# A tool's page shows what changes in the tool while it is open, without being
# loaded again: here the change comes through the API with an access token, the way
# the CLI makes it (AnnouncesChanges, live_controller.js).
class LiveUpdatesTest < ApplicationSystemTestCase
  include CacheTestHelper

  # Whether a page knows of a change it has not drawn yet
  BEHIND = "Stimulus.getControllerForElementAndIdentifier(document.querySelector('%s'), 'live').refresher.behind"

  setup do
    @user = users(:one)
    sign_in_as @user
  end

  test "a board shows a card that was made, moved, coloured and commented on elsewhere" do
    tool = tools(:project_board)
    open_live tool_board_path(tool)

    created = through_the_api :post, column_cards_path(columns(:todo)), card: { title: "From a terminal" }
    card = "#board-card-#{created["id"]}"
    assert_selector "#column-#{columns(:todo).id}-cards #{card}", text: "From a terminal"

    through_the_api :patch, tool_board_card_position_path(tool, created["id"]), column_id: columns(:in_progress).id
    assert_selector "#column-#{columns(:in_progress).id}-cards #{card}"

    through_the_api :patch, tool_board_card_path(tool, created["id"]), card: { color: "red" }
    assert_selector "#{card} [style*='background-color']"

    through_the_api :post, tool_board_card_comments_path(tool, created["id"]), body: "Looks good"
    assert_selector "#{card} span", text: /\A\s*1\s*\z/

    assert_same_page
  end

  test "a calendar whose sync stops says why above the week while it is open, on a phone too" do
    account = calendars_accounts(:icloud_account)
    open_live tool_calendar_path(account.tool)
    assert_no_selector ".sync-problem"

    account.mark_sync_error!(Calendars::Account::AUTHENTICATION_FAILED)
    account.tool.announce_change
    assert_selector ".sync-problem", text: "the calendar server didn't accept the username or password."

    assert_same_page

    page.current_window.resize_to(390, 844)
    within(".sync-problem") do
      assert_selector "a", text: "Try again", visible: true
      click_on "Settings"
    end
    assert_selector "[data-tab='calendar'] input[name='calendars_account[password]']", visible: true
  end

  test "a todo list shows a todo that was added and one that was ticked off elsewhere" do
    tool = tools(:my_todos)
    item = todo_items(:pending_one)
    open_live tool_todo_path(tool)
    assert_no_checked_field "todo-item-#{item.id}-completion"

    created = through_the_api :post, todo_list_items_path(todo_lists(:main)), item: { title: "From a terminal" }
    assert_selector "#todo-item-#{created["id"]}", text: "From a terminal"

    through_the_api :post, tool_todo_item_completion_path(tool, item)
    assert_selector "#todo-item-#{item.id}.todo-item-completed"

    assert_same_page
  end

  test "a page drawn again where it is does so without a view transition, which would hold every tap" do
    tool = tools(:my_todos)
    open_live tool_todo_path(tool)
    page.execute_script(<<~JS)
      window.transitions = 0
      const start = document.startViewTransition?.bind(document)
      if (start) document.startViewTransition = (...args) => { window.transitions++; return start(...args) }
    JS

    created = through_the_api :post, todo_list_items_path(todo_lists(:main)), item: { title: "From a terminal" }
    assert_selector "#todo-item-#{created["id"]}", text: "From a terminal"

    assert_equal 0, page.evaluate_script("window.transitions")
    assert page.evaluate_script("Boolean(document.head.querySelector('meta[name=\"view-transition\"]'))"),
      "The next visit lost its view transition"
    assert_same_page
  end

  test "a files tool shows a folder that was made and a file that was renamed elsewhere" do
    tool = tools(:my_files)
    open_live tool_files_path(tool)
    assert_selector "[data-item-name]", text: "readme.txt"

    through_the_api :post, tool_files_folders_path(tool), name: "From a terminal"
    assert_selector "[data-item-type='folder'] [data-item-name]", text: "From a terminal"

    through_the_api :patch, tool_files_item_path(tool, file_items(:readme)), file: { name: "read-me.txt" }
    assert_selector "[data-item-type='file'] [data-item-name]", text: "read-me.txt"
    assert_no_selector "[data-item-name]", text: "readme.txt"

    assert_same_page
  end

  test "files that are picked stay picked, and the page catches up when they are let go" do
    tool = tools(:my_files)
    open_live tool_files_path(tool)

    find("[data-item-type='file'][data-item-id='#{file_items(:readme).id}']").click
    assert_text "1 selected"

    through_the_api :post, tool_files_folders_path(tool), name: "Meanwhile"
    assert_waiting
    assert_text "1 selected"
    assert_no_selector "[data-item-name]", text: "Meanwhile"

    send_keys :escape
    assert_no_text "1 selected"
    assert_selector "[data-item-name]", text: "Meanwhile"
    assert_same_page
  end

  test "the file beside the list stays as it was while the list is drawn again" do
    tool = tools(:my_files)
    open_live tool_files_path(tool)

    find("[data-item-type='folder'][data-item-id='#{file_folders(:documents).id}']").click
    assert_selector ".files-pane h2", text: file_folders(:documents).name
    page.execute_script("document.querySelector('.files-pane h2').stillThere = true")
    send_keys :escape
    assert_no_text "1 selected"

    through_the_api :post, tool_files_folders_path(tool), name: "Meanwhile"
    assert_selector "[data-item-name]", text: "Meanwhile"
    assert_selector ".files-pane h2", text: file_folders(:documents).name
    assert page.evaluate_script("document.querySelector('.files-pane h2').stillThere === true"), "the pane was loaded again"

    through_the_api :patch, tool_files_folder_path(tool, file_folders(:documents)), name: "Paperwork"
    assert_selector ".files-pane h2", text: "Paperwork"
    assert_same_page
  end

  test "a documents list shows a document that was written and one that was renamed elsewhere" do
    tool = tools(:my_docs)
    open_live tool_docs_path(tool)

    created = through_the_api :post, tool_docs_documents_path(tool), docs_document: { title: "From a terminal" }
    assert_selector "[data-document-id='#{created["id"]}']", text: "From a terminal"

    through_the_api :patch, tool_docs_document_path(tool, docs_documents(:meeting_notes)), docs_document: { title: "Minutes of the meeting" }
    assert_selector "[data-document-id='#{docs_documents(:meeting_notes).id}']", text: "Minutes of the meeting"

    assert_same_page
  end

  test "a calendar shows an event that was planned elsewhere, and loses one that was called off" do
    tool = tools(:my_calendar)
    today = Time.find_zone(@user.timezone.presence || "UTC").today
    open_live tool_calendar_path(tool)

    created = through_the_api :post, tool_calendar_events_path(tool),
      calendars_event: { summary: "From a terminal", start_time: "#{today} 14:00", end_time: "#{today} 15:00" }
    assert_text "From a terminal"

    through_the_api :delete, tool_calendar_event_path(tool, created["id"])
    assert_no_text "From a terminal"

    assert_same_page
  end

  test "a mailbox shows mail that was starred or read elsewhere, and mail that a sync brought" do
    tool = tools(:my_mail)
    unread, read = mails_messages(:inbox_unread), mails_messages(:inbox_read)
    open_live tool_mails_path(tool)
    assert_selector "#conversation-#{unread.id} .font-semibold"
    assert_no_selector "#conversation-#{read.id} .mail-list-star"

    through_the_api :post, tool_mail_star_path(tool, read)
    assert_selector "#conversation-#{read.id} .mail-list-star"

    through_the_api :post, tool_mail_read_path(tool, unread)
    assert_no_selector "#conversation-#{unread.id} .font-semibold"

    # What SyncEmailsJob does after a sync that brought something
    fresh = read.dup
    fresh.update!(message_id: "fresh@example.com", uid: 4711, thread_id: "thread-fresh", subject: "Fresh from the server", sent_at: Time.current)
    tool.announce_change
    assert_selector ".mail-list-item", text: "Fresh from the server"

    assert_same_page
  end

  test "a mailbox that is picking with nothing ticked still draws new mail, and keeps picking" do
    tool = tools(:my_mail)
    read = mails_messages(:inbox_read)
    open_live tool_mails_path(tool)

    find(".mail-topbar .tool-topbar-more button").click
    find("[role=menuitem]", exact_text: "Select").click
    assert_selector "#bulk-form[data-selecting]"
    assert_no_selector "#bulk-form[data-live-busy]"

    through_the_api :post, tool_mail_star_path(tool, read)
    assert_selector "#conversation-#{read.id} .mail-list-star"
    assert_selector "#bulk-form[data-selecting]"
    assert_same_page
  end

  test "a notice with an Undo stays while the page is drawn again, and its Undo still works" do
    tool = tools(:my_mail)
    unread, read = mails_messages(:inbox_unread), mails_messages(:inbox_read)
    open_live tool_mails_path(tool)

    find("#conversation-#{unread.id} a").click(:shift)
    find("button[name='action_type'][value='archive']").click
    assert_selector ".flash-toast", text: "archived"
    wait_until_listening
    page.execute_script("window.sameWindow = true")

    through_the_api :post, tool_mail_star_path(tool, read)
    assert_selector "#conversation-#{read.id} .mail-list-star"
    assert_same_page

    within(".flash-toast") { click_button "Undo" }
    assert_selector ".flash-toast", text: "Undone."
    assert_not unread.reload.archived?
  end

  test "a form on its way to the server isn't cancelled by the page drawing itself again" do
    tool = tools(:my_mail)
    read = mails_messages(:inbox_read)
    open_live tool_mails_path(tool)

    page.execute_script("document.querySelector('main form').setAttribute('aria-busy', 'true')")
    through_the_api :post, tool_mail_star_path(tool, read)
    assert_waiting
    assert_no_selector "#conversation-#{read.id} .mail-list-star"

    page.execute_script("document.querySelector('main form[aria-busy]').removeAttribute('aria-busy')")
    assert_selector "#conversation-#{read.id} .mail-list-star"
    assert_same_page
  end

  test "a mail that is open stays open while the list beside it changes" do
    tool = tools(:my_mail)
    read = mails_messages(:inbox_read)
    open_live tool_mail_path(tool, read)
    assert_selector "turbo-frame.mail-content", text: read.subject

    through_the_api :post, tool_mail_star_path(tool, mails_messages(:inbox_unread))
    assert_selector "#conversation-#{mails_messages(:inbox_unread).id} .mail-list-star"

    assert_selector "turbo-frame.mail-content", text: read.subject
    assert_current_path tool_mail_path(tool, read)
    assert_same_page
  end

  test "a note added through the API appears in the open mailbox list and open conversation" do
    tool = tools(:my_mail)
    read = mails_messages(:inbox_read)
    open_live tool_mail_path(tool, read)
    assert_no_selector ".mail-note"

    through_the_api :post, tool_mail_notes_path(tool, read),
      body: "Picked up by agent · fix in review", status: "picked_up"

    assert_selector ".mail-thread .mail-note", text: "Picked up by agent · fix in review"
    assert_selector ".mail-list-status-picker .mail-board-status-trigger", text: "Picked up"
    assert_selector "#conversation-#{read.id} .mail-list-subject-trail .badge", text: "Picked up"
    assert_no_selector "#conversation-#{read.id}", text: "Picked up by agent"
    assert_same_page
  end

  test "a status change through the API moves the card on an open mail board" do
    tool = tools(:my_mail)
    read = mails_messages(:inbox_read)
    open_live tool_mails_board_path(tool)
    assert_selector "#mail-board-column-#{tool.id}-new #mail-board-card-#{read.id}"

    through_the_api :post, tool_mail_notes_path(tool, read),
      body: "Triaged by agent", status: "waiting_on_us"

    assert_selector "#mail-board-column-#{tool.id}-waiting_on_us #mail-board-card-#{read.id}"
    assert_selector "#mail-board-card-#{read.id} .mail-board-card-note", text: "Triaged by agent"

    through_the_api :post, tool_mail_board_move_path(tool, read), column: "done"
    assert_selector "#mail-board-column-#{tool.id}-done #mail-board-card-#{read.id}"
    assert_same_page
  end

  test "mail that is ticked stays ticked, and the list catches up when it is let go" do
    tool = tools(:my_mail)
    read = mails_messages(:inbox_read)
    open_live tool_mails_path(tool)

    find("#conversation-#{read.id} a").click(:shift)
    assert find("#conversation-#{read.id} input[type='checkbox']").checked?

    through_the_api :post, tool_mail_star_path(tool, read)
    assert_waiting
    assert find("#conversation-#{read.id} input[type='checkbox']", visible: :all).checked?
    assert_no_selector "#conversation-#{read.id} .mail-list-star"

    find("#conversation-#{read.id} input[type='checkbox']").click
    assert_no_selector "#bulk-form[data-selecting]"
    assert_selector "#conversation-#{read.id} .mail-list-star"
    assert_same_page
  end

  test "a mail that is being written is never drawn again under its writer" do
    tool = tools(:my_mail)
    visit new_tool_mail_path(tool)
    wait_for_stimulus "presence", "main"
    assert_no_selector "main[data-controller~='live']"

    visit new_tool_mail_path(tool, reply_to: mails_messages(:inbox_read).id)
    wait_for_stimulus "presence", "main"
    assert_no_selector "main[data-controller~='live']"
  end

  test "a draft sent elsewhere while it is open here says so, and can't be sent from here again" do
    tool = tools(:my_mail)
    draft = mails_messages(:draft_message)
    visit new_tool_mail_path(tool, draft_id: draft.id)
    wait_for_stimulus "compose"
    wait_for_stimulus "presence", "main"
    page.document.synchronize do
      raise Capybara::ExpectationNotMet unless page.evaluate_script(
        "Stimulus.getControllerForElementAndIdentifier(document.querySelector('main'), 'presence').listening === true")
    end
    assert_no_text "sent or deleted elsewhere"
    assert_button "Send", disabled: false

    # What `dobase mail send --draft` does: the draft goes, and the mailbox is told
    draft.destroy!
    tool.announce_change

    assert_text "This draft was sent or deleted elsewhere"
    assert_button "Send", disabled: true
    assert_button "Save Draft", disabled: true
  end

  test "a draft made and changed through the API stays sendable here while the mailbox changes" do
    tool = tools(:my_mail)
    created = through_the_api :post, tool_mail_drafts_path(tool), to: "ann@example.com", subject: "From a terminal", body: "<p>Hello</p>"
    visit new_tool_mail_path(tool, draft_id: created["id"])
    wait_for_stimulus "compose"
    wait_for_stimulus "presence", "main"
    page.document.synchronize do
      raise Capybara::ExpectationNotMet unless page.evaluate_script(
        "Stimulus.getControllerForElementAndIdentifier(document.querySelector('main'), 'presence').listening === true")
    end

    # Changed elsewhere, and other mail in the box too: each is announced to this page
    through_the_api :patch, tool_mail_draft_path(tool, created["id"]), subject: "From a terminal, again"
    wait_for_draft_check
    through_the_api :post, tool_mail_star_path(tool, mails_messages(:inbox_unread))
    wait_for_draft_check

    assert_no_text "sent or deleted elsewhere"
    assert_button "Send", disabled: false
  end

  test "an open document's list shows a document that was written elsewhere, and keeps its contents" do
    tool = tools(:my_docs)
    document = docs_documents(:meeting_notes)
    document.update!(content: "<h1>Introduction</h1><p>Start</p><h2>Milestones</h2><p>Middle</p>")
    page.current_window.resize_to(1800, 1000)
    open_live tool_docs_document_path(tool, document)
    within("[data-document-toc-target='rail']") { assert_selector "button", text: "Milestones" }

    created = through_the_api :post, tool_docs_documents_path(tool), docs_document: { title: "From a terminal" }
    assert_selector ".docs-list-pane [data-document-id='#{created["id"]}']", text: "From a terminal"

    assert_selector ".docs-list-pane a[aria-current='page']", text: document.title
    within("[data-document-toc-target='rail']") { assert_selector "button", text: "Milestones" }
    assert_selector ".document-view", text: "Middle"
    assert_same_page
  end

  test "a document's editor, and a form, are not such pages" do
    visit edit_tool_docs_document_path(tools(:my_docs), docs_documents(:meeting_notes))
    wait_for_stimulus "presence", "main"
    assert_no_selector "main[data-controller~='live']"

    visit new_tool_calendar_event_path(tools(:my_calendar))
    wait_for_stimulus "presence", "main"
    assert_no_selector "main[data-controller~='live']"
  end

  test "a page with a card's title half written waits, and shows the change once that is gone" do
    tool = tools(:project_board)
    open_live tool_board_path(tool)

    # Half a title, left for a moment: the cursor is somewhere else
    title = "#board-column-#{columns(:todo).id} textarea[name='card[title]']"
    find("#board-column-#{columns(:todo).id}").click_on "Add card"
    find(title).set("Half a tho")
    page.execute_script("document.activeElement.blur()")

    created = through_the_api :post, column_cards_path(columns(:done)), card: { title: "Meanwhile" }
    assert_waiting
    assert_no_selector "#board-card-#{created["id"]}"
    assert_equal "Half a tho", find(title).value

    find("#board-column-#{columns(:todo).id}").click_on "Cancel"
    assert_selector "#board-card-#{created["id"]}", text: "Meanwhile"
    assert_same_page
  end

  test "a card that is open stays open, and the board behind it catches up when it closes" do
    tool = tools(:project_board)
    open_live tool_board_path(tool)

    find("#board-card-#{cards(:first_task).id}").click
    assert_selector "dialog[open]", text: "First task"

    created = through_the_api :post, column_cards_path(columns(:done)), card: { title: "Meanwhile" }
    assert_waiting
    assert_selector "dialog[open]", text: "First task"

    send_keys :escape
    assert_no_selector "dialog[open]"
    assert_selector "#board-card-#{created["id"]}", text: "Meanwhile"
  end

  test "what a colleague does in their browser shows in yours" do
    tool = tools(:shared_board)
    column = tool.board.columns.create!(name: "Doing", position: 0)
    open_live tool_board_path(tool)

    using_session("colleague") do
      sign_in_as users(:two)
      visit tool_board_path(tool)
      find("#board-column-#{column.id}").click_on "Add card"
      find("#board-column-#{column.id} textarea[name='card[title]']").send_keys("From across the room", :enter)
      assert_selector ".board-card", text: "From across the room"
    end

    assert_selector ".board-card", text: "From across the room"
    assert_same_page
  end

  test "the page that made a change doesn't draw itself again for it" do
    tool = tools(:my_todos)
    item = todo_items(:pending_one)
    open_live tool_todo_path(tool)
    # What the page makes of each change it is told of: one more to draw, or its own
    page.execute_script("window.heard = []
      document.querySelector('main').addEventListener('presence:changed', () => window.heard.push(#{BEHIND % "main"}))")

    find("#todo-item-#{item.id}-completion").click
    assert_db_change -> { item.reload.completed? }
    page.document.synchronize do
      raise Capybara::ExpectationNotMet, "The page wasn't told of the change" if page.evaluate_script("window.heard.length").zero?
    end
    assert_equal [ false ], page.evaluate_script("window.heard")

    # Someone else's is one to draw
    through_the_api :post, todo_list_items_path(todo_lists(:main)), item: { title: "From a terminal" }
    assert_selector ".todo-item", text: "From a terminal"
    assert_equal [ false, true ], page.evaluate_script("window.heard")
  end

  test "a tile in the workspace's own page shows it, and nothing but that tile is drawn again" do
    tool = tools(:my_todos)
    tile = ".workspace-tile turbo-frame.tile-frame"
    page.driver.browser.manage.delete_cookie("workspace")
    visit workspace_path(open: tool_path(tool))
    wait_for_stimulus "workspace"
    assert_selector "#{tile} .tile-page h1", text: tool.name
    wait_until_listening "#{tile} .tile-page"
    page.execute_script("window.pageBefore = document.querySelector('.workspace-bar'); window.tileBefore = document.querySelector(arguments[0])", "#{tile} .tile-page")

    created = through_the_api :post, todo_list_items_path(todo_lists(:main)), item: { title: "From a terminal" }

    assert_selector "#{tile} #todo-item-#{created["id"]}", text: "From a terminal"
    assert page.evaluate_script("window.pageBefore === document.querySelector('.workspace-bar')"), "The page around the tiles was replaced"
    assert page.evaluate_script("window.tileBefore === document.querySelector(arguments[0])", "#{tile} .tile-page"), "The tile's page was replaced, not laid over"
    assert_current_path workspace_path

    # And what is done in the tile itself is its own, not one more to draw
    item = todo_items(:pending_one)
    page.execute_script("window.heard = []
      window.tileBefore.addEventListener('presence:changed', () => window.heard.push(#{BEHIND % "#{tile} .tile-page"}))")
    find("#{tile} #todo-item-#{item.id}-completion").click
    assert_db_change -> { item.reload.completed? }
    page.document.synchronize do
      raise Capybara::ExpectationNotMet, "The tile wasn't told of the change" if page.evaluate_script("window.heard.length").zero?
    end
    assert_equal [ false ], page.evaluate_script("window.heard")
  end

  test "after the line was down every tile draws itself again, not just the first" do
    board, todos = tools(:project_board), tools(:my_todos)
    page.driver.browser.manage.delete_cookie("workspace")
    visit workspace_path(open: tool_path(board))
    wait_for_stimulus "workspace"
    page.execute_script("window.dispatchEvent(new CustomEvent('workspace:open', { detail: { url: arguments[0] } }))", tool_path(todos))
    [ board, todos ].each do |tool|
      assert_selector ".tile-frame .tile-page h1", text: tool.name
    end
    assert_selector ".tile-page [data-controller~='presence'], .tile-page[data-controller~='presence']", count: 2
    wait_until_listening ".tile-frame .tile-page"

    the_line_drops
    cards(:first_task).update!(title: "Renamed while asleep")
    todo_items(:pending_one).update!(title: "Changed while asleep")
    the_line_is_back

    assert_text "Renamed while asleep"
    assert_text "Changed while asleep"
  end

  test "a change made after a page was drawn and before it listens is shown" do
    with_a_cache do
      tool = tools(:project_board)
      visit tool_todo_path(tools(:my_todos))
      wait_until_listening
      # The line is down as the board is opened, so the board is drawn and can't listen yet
      the_line_drops
      page.execute_script("window.sameWindow = true; Turbo.visit(arguments[0])", tool_board_path(tool))
      assert_selector "h1", text: tool.name
      wait_for_stimulus "live"

      created = through_the_api :post, column_cards_path(columns(:todo)), card: { title: "Made in the gap" }
      assert_no_selector "#board-card-#{created["id"]}", wait: 1

      the_line_is_back
      assert_selector "#board-card-#{created["id"]}", text: "Made in the gap"
      assert_same_page
    end
  end

  test "a page nothing changed for is not drawn a second time as it begins to listen" do
    with_a_cache do
      tool = tools(:project_board)
      through_the_api :post, column_cards_path(columns(:todo)), card: { title: "Made before" }
      open_live tool_board_path(tool)
      sleep 0.5
      assert_equal false, page.evaluate_script(format(BEHIND, "main"))

      drawn = page.evaluate_script("performance.getEntriesByType('resource').filter((e) => new URL(e.name).pathname === location.pathname).length")
      assert_equal 0, drawn
    end
  end

  test "someone who can't open the tool hears nothing of it" do
    tool = tools(:project_board)
    assert_not tool.accessible_by?(users(:two))

    using_session("colleague") do
      sign_in_as users(:two)
      open_live tool_board_path(tools(:shared_board))
      page.execute_script("window.heard = 0; document.querySelector('main').addEventListener('presence:changed', () => window.heard++)")
    end

    through_the_api :post, column_cards_path(columns(:todo)), card: { title: "Not theirs" }
    # (their own board does tell them: what they'd hear is heard by now)
    through_the_api :post, column_cards_path(tools(:shared_board).board.columns.create!(name: "Shared", position: 0)), card: { title: "Theirs too" }

    using_session("colleague") do
      assert_selector ".board-card", text: "Theirs too"
      assert_equal 1, page.evaluate_script("window.heard")
      assert_no_text "Not theirs"
    end
  end

  private
    def open_live(path)
      visit path
      wait_until_listening
      page.execute_script("window.sameWindow = true")
    end

    # Nothing loaded the page again: what was put on its window is still there
    # A laptop that sleeps: the line is closed, and stays so until the_line_is_back
    def the_line_drops
      with_the_line("consumer.connection.open = () => false; consumer.connection.close({ allowReconnect: false })")
      sleep 0.5
    end

    def the_line_is_back
      # (as the monitor does it, which is what makes it a line that came back)
      with_the_line("delete consumer.connection.open; consumer.connection.monitor.reconnectAttempts = 1; consumer.connection.open()")
    end

    def with_the_line(script)
      page.evaluate_async_script(<<~JS)
        const done = arguments[arguments.length - 1]
        import("channels/consumer").then(({ default: consumer }) => { #{script}; done() })
      JS
    end

    def assert_same_page
      assert page.evaluate_script("window.sameWindow === true"), "The page was loaded again"
    end

    # The page heard of a change, had its moment to draw it, and didn't
    def assert_waiting
      page.document.synchronize do
        raise Capybara::ExpectationNotMet, "The page has heard of no change it still has to draw" unless page.evaluate_script(BEHIND % "main")
      end
      sleep 0.6
      assert page.evaluate_script(BEHIND % "main"), "The page drew itself again while it was in use"
    end

    # The compose page heard of a change and asked whether its draft is still there
    def wait_for_draft_check
      compose = "Stimulus.getControllerForElementAndIdentifier(document.querySelector('[data-controller~=\"compose\"]'), 'compose')"
      page.document.synchronize do
        raise Capybara::ExpectationNotMet, "The draft wasn't checked" unless page.evaluate_script("#{compose}.draftChecked !== undefined")
      end
      page.evaluate_async_script("#{compose}.draftChecked.then(() => { #{compose}.draftChecked = undefined; arguments[0]() })")
    end

    # What the CLI does: a request to the JSON API with an access token
    def through_the_api(verb, path, user: @user, **body)
      @tokens ||= {}
      @tokens[user] ||= user.access_tokens.create!(name: "Terminal", permission: "write").token

      uri = URI.join(page.server_url, path)
      request = Net::HTTP.const_get(verb.to_s.capitalize).new(uri,
        "Authorization" => "Bearer #{@tokens[user]}", "Accept" => "application/json", "Content-Type" => "application/json")
      request.body = body.to_json
      response = Net::HTTP.start(uri.host, uri.port) { |http| http.request(request) }

      assert_operator response.code.to_i, :<, 300, "#{verb.upcase} #{path} answered #{response.code}: #{response.body}"
      response.body.present? ? JSON.parse(response.body) : nil
    end
end
