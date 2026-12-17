# frozen_string_literal: true

require "application_system_test_case"
require "net/http"

class MailBoardTest < ApplicationSystemTestCase
  LIVE = "Stimulus.getControllerForElementAndIdentifier(document.querySelector('main'), 'live')"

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
      assert_selector ".mail-list-subject-trail .badge", text: "Picked up"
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

  test "opening a card keeps the board, updates the address, reloads open, and closes with Esc and x" do
    unread = mails_messages(:inbox_unread)
    read = mails_messages(:inbox_read)

    visit tool_mails_board_path(@tool)
    wait_for_turbo
    wait_for_stimulus "mail-board"

    find("#mail-board-card-#{unread.id}").click
    assert_selector ".mail-board-column", count: 5
    assert_selector ".mail-board-panel .mail-subject", text: "Welcome to Dobase"
    assert_selector "#mail-board-card-#{unread.id}.selected[aria-current='true']"
    assert_includes current_url, "open=#{unread.id}"

    # Opening a second card updates the panel and URL; Back returns to the previous open card
    find("#mail-board-card-#{read.id}").click
    assert_selector ".mail-board-panel .mail-subject", text: "Your weekly report"
    assert_selector "#mail-board-card-#{read.id}.selected[aria-current='true']"
    assert_includes current_url, "open=#{read.id}"

    # Reload reopens the panel with the conversation
    visit current_url
    wait_for_turbo
    wait_for_stimulus "mail-board"
    assert_selector ".mail-board-column", count: 5
    assert_selector ".mail-board-panel .mail-subject", text: "Your weekly report"
    assert_selector "#mail-board-card-#{read.id}.selected[aria-current='true']"

    # Esc closes the panel and returns keyboard focus to the card
    page.send_keys(:escape)
    assert_no_selector ".mail-board-panel .mail-detail-header", visible: true
    assert_selector ".mail-board-column", count: 5
    assert_selector "#mail-board-card-#{read.id}:focus"
    assert_not_includes current_url, "open="

    # Reopen and close with the x button
    find("#mail-board-card-#{unread.id}").click
    assert_selector ".mail-board-panel .mail-subject", text: "Welcome to Dobase"
    find(".mail-board-panel a[title='Close']").click
    assert_no_selector ".mail-board-panel .mail-detail-header", visible: true
    assert_selector ".mail-board-column", count: 5
    assert_selector "#mail-board-card-#{unread.id}:focus"
  end

  test "Open in a card's menu opens the conversation and takes its unread dot away without drawing the board again" do
    unread = mails_messages(:inbox_unread)
    card = "#mail-board-card-#{unread.id}"

    visit tool_mails_board_path(@tool)
    wait_until_listening
    assert_selector "#{card}.unread [data-unread-dot]"
    page.execute_script(<<~JS)
      window.redrawn = 0
      document.addEventListener("turbo:before-render", () => window.redrawn++)
    JS

    find("#{card} .mail-board-card-from").right_click
    find(".context-menu [role=menuitem]", text: "Open").click

    assert_selector ".mail-board-panel .mail-subject", text: "Welcome to Dobase"
    assert_selector "#{card}.selected[aria-current='true']"
    assert_no_selector "#{card} [data-unread-dot]"
    assert_no_selector "#{card}.unread"
    sleep 0.6
    assert_equal 0, page.evaluate_script("window.redrawn"), "The board was drawn again"
  end

  test "a reply being written in the panel holds the board back, which draws a change once the reply is closed" do
    unread = mails_messages(:inbox_unread)
    read = mails_messages(:inbox_read)

    visit tool_mails_board_path(@tool, open: unread.id, folder: "inbox")
    wait_until_listening
    assert_selector "#mail-board-column-#{@tool.id}-new #mail-board-card-#{read.id}"

    find(".mail-board-panel .mail-reply-bar a", text: "Reply…").click
    assert_selector ".mail-board-panel form[data-controller~='compose']"
    wait_for_compose_editor
    find(".mail-board-panel rhino-editor [contenteditable]").send_keys("On it this afternoon")
    assert_selector ".mail-board-panel rhino-editor [contenteditable]", text: "On it this afternoon"
    page.execute_script("document.activeElement.blur()")
    assert page.evaluate_script("document.activeElement === document.body"), "The keyboard is still in the reply"

    through_the_api :post, tool_mail_board_move_path(@tool, read), column: "picked_up"
    page.document.synchronize do
      raise Capybara::ExpectationNotMet, "The board has heard of no change yet" unless page.evaluate_script("#{LIVE}.refresher.behind")
    end
    sleep 0.6
    assert page.evaluate_script("#{LIVE}.refresher.behind"), "The board drew itself again while a reply was being written"

    assert_selector "#mail-board-column-#{@tool.id}-new #mail-board-card-#{read.id}"
    assert_selector ".mail-board-panel form[data-controller~='compose']"
    assert_selector ".mail-board-panel rhino-editor [contenteditable]", text: "On it this afternoon"

    find(".mail-board-panel form[data-controller~='compose'] a[title='Close']").click
    assert_no_selector ".mail-board-panel form[data-controller~='compose']"
    assert_selector "#mail-board-column-#{@tool.id}-picked_up #mail-board-card-#{read.id}"
    assert_no_selector "#mail-board-column-#{@tool.id}-new #mail-board-card-#{read.id}"
  end

  test "a drawing of the board that the panel's own visit cancels is tried again" do
    unread = mails_messages(:inbox_unread)
    read = mails_messages(:inbox_read)

    visit tool_mails_board_path(@tool, open: unread.id, folder: "inbox")
    wait_until_listening
    page.execute_script(%(document.querySelector("main").insertAdjacentHTML("beforeend", "<span data-live-busy id='held'></span>")))
    through_the_api :post, tool_mail_board_move_path(@tool, read), column: "picked_up"
    page.document.synchronize do
      raise Capybara::ExpectationNotMet, "The board has heard of no change yet" unless page.evaluate_script("#{LIVE}.refresher.behind")
    end

    # The board starts drawing itself just as the panel's answer is drawn: the panel's
    # visit (data-turbo-action="advance") cancels the drawing (CI, 15 and 17 December 2026).
    # Its own timer stopped, only the cancelled visit can make the board try again.
    page.execute_script(<<~JS)
      window.sameWindow = true
      const live = #{LIVE}
      const panel = document.querySelector(".mail-board-panel")
      panel.addEventListener("turbo:before-frame-render", () => {
        document.getElementById("held").remove()
        live.refresher.stop()
        live.draw()
        const drawing = Turbo.session.navigator.currentVisit
        document.addEventListener("turbo:visit", () => { window.drawingWas ??= drawing.state }, { once: true })
      }, { once: true })
      panel.querySelector("a[title='Close']").click()
    JS

    assert_no_selector ".mail-board-panel .mail-subject"
    assert_equal "canceled", page.evaluate_script("window.drawingWas"), "The panel's visit didn't cancel the drawing"
    assert_selector "#mail-board-column-#{@tool.id}-picked_up #mail-board-card-#{read.id}"
    assert page.evaluate_script("window.sameWindow"), "The page was loaded anew"
  end

  test "status change in the panel moves the card while the panel stays, and archive removes both" do
    unread = mails_messages(:inbox_unread)

    visit tool_mails_board_path(@tool, open: unread.id, folder: "inbox")
    wait_for_turbo
    wait_for_stimulus "mail-board"

    assert_selector "#mail-board-column-#{@tool.id}-new #mail-board-card-#{unread.id}.selected"
    assert_selector ".mail-board-panel .mail-subject", text: "Welcome to Dobase"

    # Change status via the panel's status picker -> card moves to Picked up while panel stays open
    find(".mail-board-panel .mail-board-status-trigger").click
    find("#mail-board-status-menu-#{@tool.id} [role=menuitem]", text: "Picked up").click

    assert_db_change -> { unread.note_status == "picked_up" }
    assert_selector "#mail-board-column-#{@tool.id}-picked_up #mail-board-card-#{unread.id}.selected"
    assert_selector ".mail-board-panel .mail-subject", text: "Welcome to Dobase"
    assert_selector ".mail-board-panel .mail-notes-drawer-toggle .badge", text: "Picked up"

    # Clear back to New via notes drawer -> card moves back to New while panel stays open
    wait_for_stimulus "collapse", ".mail-board-panel .mail-notes-aside"
    find(".mail-board-panel .mail-notes-drawer-toggle").click
    within(".mail-board-panel .mail-notes-aside") do
      click_button "Clear"
    end
    assert_db_change -> { unread.note_status.nil? }
    assert_selector "#mail-board-column-#{@tool.id}-new #mail-board-card-#{unread.id}.selected"
    assert_selector ".mail-board-panel .mail-subject", text: "Welcome to Dobase"

    # Archive from the panel -> card is gone, panel closes, undo notice shows
    find(".mail-board-panel a[title='Archive (e)']").click
    assert_db_change -> { unread.reload.archived? }
    assert_no_selector "#mail-board-card-#{unread.id}"
    assert_no_selector ".mail-board-panel .mail-detail-header", visible: true
    assert_selector ".flash-notice", text: "Email archived."
  end

  test "on a phone opening a card shows a full-screen sheet and back returns to the same column tab" do
    unread = mails_messages(:inbox_unread)
    @account.notes.create!(thread_key: unread.thread_key, user: @user, body: "Needs reply", status: "waiting_on_us")
    page.current_window.resize_to(390, 844)

    visit tool_mails_board_path(@tool)
    wait_for_turbo
    wait_for_stimulus "mail-board"

    find(".mail-board-tab[data-column='waiting_on_us']").click
    assert_selector "#mail-board-panel-#{@tool.id}-waiting_on_us[data-active='true']", visible: true
    assert_selector "#mail-board-panel-#{@tool.id}-waiting_on_us #mail-board-card-#{unread.id}"

    find("#mail-board-card-#{unread.id}").click
    assert_selector ".mail-board-panel .mail-subject", text: "Welcome to Dobase"
    assert_no_selector ".mail-board-tabs", visible: true

    # Panel's back arrow returns to the same column tab
    find(".mail-board-panel a[aria-label='Back to board']").click
    assert_no_selector ".mail-board-panel .mail-detail-header", visible: true
    assert_selector ".mail-board-tab[data-column='waiting_on_us'][aria-selected='true']", visible: true
    assert_selector "#mail-board-panel-#{@tool.id}-waiting_on_us[data-active='true']", visible: true
  ensure
    page.current_window.resize_to(1400, 1400)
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

    # Open the moved card and verify the status-only note renders in the notes drawer
    find("#mail-board-card-#{unread.id}").click
    wait_for_stimulus "collapse", ".mail-board-panel .mail-notes-aside"
    find(".mail-board-panel .mail-notes-drawer-toggle").click
    assert_selector ".mail-note", text: /#{@user.name} set the status to\s+Waiting on us/
  end

  private
    def wait_until_listening
      wait_for_turbo
      wait_for_stimulus "mail-board"
      wait_for_stimulus "live", "main"
      page.document.synchronize do
        raise Capybara::ExpectationNotMet, "The page isn't listening to its tool yet" unless page.evaluate_script(
          "Stimulus.getControllerForElementAndIdentifier(document.querySelector('main'), 'presence')?.listening === true")
      end
    end

    def wait_for_compose_editor
      wait_for_stimulus "compose"
      page.document.synchronize do
        raise Capybara::ExpectationNotMet, "The editor hasn't started" unless page.evaluate_script("Boolean(document.querySelector('.mail-board-panel rhino-editor')?.hasInitialized)")
      end
    end


    # What the CLI does: a request to the JSON API with an access token
    def through_the_api(verb, path, **body)
      @token ||= @user.access_tokens.create!(name: "Terminal", permission: "write").token

      uri = URI.join(page.server_url, path)
      request = Net::HTTP.const_get(verb.to_s.capitalize).new(uri,
        "Authorization" => "Bearer #{@token}", "Accept" => "application/json", "Content-Type" => "application/json")
      request.body = body.to_json
      response = Net::HTTP.start(uri.host, uri.port) { |http| http.request(request) }

      assert_operator response.code.to_i, :<, 300, "#{verb.upcase} #{path} answered #{response.code}: #{response.body}"
    end
end
