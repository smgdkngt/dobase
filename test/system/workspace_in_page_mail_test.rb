# frozen_string_literal: true

require "application_system_test_case"

# A mailbox as a tile in the workspace's own page (workspace_controller.js#inThisPage).
# What every such tile does is in workspace_in_page_test.rb; this is what mail has of
# its own: a conversation read beside its list or in its place, by the tile's width;
# the tile's address following what is read; and a message being written that is not
# dropped without a word.
class WorkspaceInPageMailTest < ApplicationSystemTestCase
  include ActiveJob::TestHelper

  TILE = ".workspace-tile:not([hidden], [data-leaving])"
  MAIL = "#{TILE} > turbo-frame.tile-frame"

  setup do
    @tool = tools(:my_mail)
    @message = mails_messages(:inbox_unread)
    sign_in_as users(:one)
    page.driver.browser.manage.delete_cookie("workspace")
    visit workspace_path(open: tool_path(@tool))
    wait_for_stimulus "workspace"
    assert_selector "#{MAIL} .mail-list-item", text: "Welcome to Dobase"
    wait_for_stimulus "mail-keyboard"
    within(".workspace-hint") { click_on "Got it" }
  end

  test "a conversation is read beside its list, and the tile is where it is" do
    find("#{MAIL} .mail-list-item", text: "Welcome to Dobase").click

    assert_selector "#{MAIL} .mail-subject", text: "Welcome to Dobase"
    assert_selector "#{MAIL} .mail-list-item", text: "Your weekly report"
    assert_current_path workspace_path
    assert_db_change -> { WorkspaceLayout.find_by(user: users(:one))&.state.to_json.to_s.include?("/mails/#{@message.id}") }

    # The window loaded again: the tile comes back with the conversation open
    visit workspace_path
    wait_for_stimulus "workspace"
    assert_selector "#{MAIL} .mail-subject", text: "Welcome to Dobase"
    assert_selector "#{MAIL} .mail-list-item", text: "Your weekly report"
  end

  test "in a narrow tile a conversation takes the list's place, and the arrow back brings the list" do
    beside_another_tile
    assert_no_selector "#{MAIL} .mail-detail-header", visible: true

    find("#{MAIL} .mail-list-item", text: "Welcome to Dobase").click
    assert_selector "#{MAIL} .mail-subject", text: "Welcome to Dobase"
    assert_no_selector "#{MAIL} .mail-list-item", visible: true

    find("#{MAIL} .mail-detail-header > a:first-child").click
    assert_selector "#{MAIL} .mail-list-item", text: "Welcome to Dobase"
    assert_current_path workspace_path
  end

  test "in a narrow tile Escape goes from a conversation back to the list before it leaves the tool" do
    beside_another_tile
    find("#{MAIL} .mail-list-item", text: "Welcome to Dobase").click
    assert_selector "#{MAIL} .mail-subject", text: "Welcome to Dobase"
    assert_no_selector "#{MAIL} .mail-list-item", visible: true

    page.send_keys(:escape)
    assert_selector "#{MAIL} .mail-list-item", text: "Welcome to Dobase"
    assert_no_selector "#{MAIL} .mail-detail-header", visible: true
    assert_no_selector "#{TILE}:focus"

    page.send_keys(:escape)
    page.send_keys(:escape)
    assert_selector "#{TILE}:focus"
    assert_selector MAIL, count: 1
  end

  test "in a narrow tile Escape goes from a draft back to the list before it leaves the tool" do
    beside_another_tile
    find("#{MAIL} button[popovertarget^='mail-folder-menu']").click
    within("#{MAIL} [id^=mail-folder-menu]") { click_on "Drafts" }
    find("#{MAIL} .mail-list-item a", text: "Draft email").click
    assert_selector "#{MAIL} .compose-header h1", text: "Edit Draft"
    wait_for_compose_editor
    find("#{MAIL} .tile-page").execute_script("this.focus()")

    page.send_keys(:escape)
    assert_selector "#{MAIL} .mail-list-item", text: "Draft email"
    assert_no_selector "#{MAIL} .compose-header", visible: true
    assert_no_selector "#{TILE}:focus"
    assert_selector MAIL, count: 1
  end

  test "in a narrow tile a draft opened from Drafts shows a way back to Drafts" do
    beside_another_tile
    find("#{MAIL} button[popovertarget^='mail-folder-menu']").click
    within("#{MAIL} [id^=mail-folder-menu]") { click_on "Drafts" }
    assert_selector "#{MAIL} .mail-list-item", text: "Draft email"

    find("#{MAIL} .mail-list-item a", text: "Draft email").click
    assert_selector "#{MAIL} .compose-header h1", text: "Edit Draft"
    assert_selector "#{MAIL} .compose-back", visible: true
    assert_no_selector "#{MAIL} .compose-header a[title='Close']", visible: true
    assert_no_selector "#{MAIL} .mail-list-item", visible: true

    find("#{MAIL} .compose-back").click
    assert_selector "#{MAIL} .mail-list-item", text: "Draft email"
    assert_selector "#{MAIL} .mail-folder-picker button", text: "Drafts"
    assert_no_selector "#{MAIL} .compose-header", visible: true
    assert_selector MAIL, count: 1
    assert_current_path workspace_path
  end

  test "in a narrow tile a draft opened without a folder goes back to the inbox" do
    draft = mails_messages(:draft_message)
    visit workspace_path(open: new_tool_mail_path(@tool, draft_id: draft.id))
    wait_for_stimulus "workspace"
    assert_selector "#{MAIL} .compose-header h1", text: "Edit Draft"
    wait_for_stimulus "compose"
    beside_another_tile

    assert_selector "#{MAIL} .compose-back", visible: true
    find("#{MAIL} .compose-back").click

    assert_selector "#{MAIL} .mail-list-item", text: "Welcome to Dobase"
    assert_selector "#{MAIL} .mail-folder-picker button", text: "Inbox"
    assert_selector MAIL, count: 1
    assert_current_path workspace_path
  end

  test "in a narrow tile typing in a draft and pressing back saves it without asking" do
    draft = mails_messages(:draft_message)
    beside_another_tile
    find("#{MAIL} button[popovertarget^='mail-folder-menu']").click
    within("#{MAIL} [id^=mail-folder-menu]") { click_on "Drafts" }
    find("#{MAIL} .mail-list-item a", text: "Draft email").click
    assert_selector "#{MAIL} form[data-controller~='compose']"
    wait_for_compose_editor

    find("#{MAIL} input[name='subject']").set("Updated before leaving")
    find("#{MAIL} .compose-back").click

    assert_selector "#{MAIL} .mail-list-item", text: "Updated before leaving"
    assert_db_change -> { draft.reload.subject == "Updated before leaving" }
    assert_selector MAIL, count: 1
    assert_current_path workspace_path
  end

  # Archive and Delete are links Turbo sends as a form it makes outside the tile: the
  # workspace still knows which tile pressed them (workspace_controller.js#tileFrameOf),
  # and takes that tile on to the conversation below, instead of drawing it again where it was
  test "an open conversation is archived, and the tile goes on to the next one in the list" do
    find("#{MAIL} .mail-list-item", text: "Welcome to Dobase").click
    assert_selector "#{MAIL} .mail-subject", text: "Welcome to Dobase"

    find("#{MAIL} [title='Archive (e)']").click

    assert_db_change -> { @message.reload.archived? }
    assert_selector "#{MAIL} .mail-subject", text: "Your weekly report"
    assert_no_selector "#{MAIL} .mail-list-item", text: "Welcome to Dobase"
    assert_selector MAIL, count: 1
    assert_current_path workspace_path
  end

  test "a conversation trashed with # in the tile makes way for the next one in the list" do
    find("#{MAIL} .mail-list-item", text: "Welcome to Dobase").click
    assert_selector "#{MAIL} .mail-subject", text: "Welcome to Dobase"

    page.send_keys("#")

    assert_db_change -> { @message.reload.trashed? }
    assert_selector "#{MAIL} .mail-subject", text: "Your weekly report"
    assert_no_selector "#{MAIL} .mail-list-item", text: "Welcome to Dobase"
    assert_current_path workspace_path
  end

  # The form is answered with "back where you came from", which for a tile in this page
  # was the workspace's own address: the window became the start page without a tool
  test "a sender is trusted with images from an open mail, and the mail stays open in its tile" do
    @message.update!(body_html: %(<p>Hello</p><img src="https://tracker.example.com/logo.png">))
    find("#{MAIL} .mail-list-item", text: "Welcome to Dobase").click
    assert_selector "#{MAIL} .mail-subject", text: "Welcome to Dobase"

    find("#{MAIL} button[aria-label='Always show images from sender@example.com']").click

    assert_selector "#{MAIL} .email-images-note-quiet", text: "Images shown for this sender"
    assert @tool.mail_account.shows_images_from?("sender@example.com")
    assert_selector "#{MAIL} .mail-subject", text: "Welcome to Dobase"
    assert_selector "#{MAIL} .mail-list-item", text: "Your weekly report"
    assert_no_text "Create your first tool"
    assert_selector MAIL, count: 1
    assert_current_path workspace_path

    find("#{MAIL} button[aria-label='Stop showing images from sender@example.com']").click

    assert_selector "#{MAIL} button", text: "Always for this sender"
    assert_selector "#{MAIL} .mail-subject", text: "Welcome to Dobase"
    assert_selector MAIL, count: 1
    assert_current_path workspace_path
  end

  test "j and k go through the conversations, and the tile's own keys stay its own" do
    find("#{MAIL} .tile-page").execute_script("this.focus()")
    page.send_keys("j")
    assert_selector "#{MAIL} .mail-subject"
    first = find("#{MAIL} .mail-subject").text

    page.send_keys("j")
    assert_no_selector "#{MAIL} .mail-subject", text: first
    page.send_keys("k")
    assert_selector "#{MAIL} .mail-subject", text: first
    assert_current_path workspace_path
  end

  test "a message is written in the tile, and the tile is not closed over it without asking" do
    find("#{MAIL} .tile-page").execute_script("this.focus()")
    page.send_keys("c")
    assert_selector "#{MAIL} form[data-controller~='compose']"
    wait_for_stimulus "compose"
    find("#{MAIL} input[name='subject']").set("Half a thought")

    find(MAIL).find(:xpath, "..").find("button[title^='Close this tile']", visible: :all).execute_script("this.click()")
    within("dialog#turbo-confirm-dialog[open]") do
      assert_text "unfinished work"
      click_on "Cancel"
    end
    assert_selector "#{MAIL} input[name='subject']"
    assert_equal "Half a thought", find("#{MAIL} input[name='subject']").value
    # Asked about, what was written was saved on its way: it would be there if the tile went
    assert_db_change(-> { @tool.mail_account.messages.drafts.exists?(subject: "Half a thought") })
  end

  test "a message that saved itself in the tile is closed without a question, and stays a draft" do
    find("#{MAIL} .tile-page").execute_script("this.focus()")
    page.send_keys("c")
    assert_selector "#{MAIL} form[data-controller~='compose']"
    wait_for_stimulus "compose"
    find("#{MAIL} form[data-controller~='compose']").execute_script("this.dataset.composeAutosaveDelayValue = '3000'")
    find("#{MAIL} input[name='subject']").set("A whole thought")
    within(MAIL) { assert_selector "[data-compose-target='saveStatus']", text: "Saved", wait: 10 }

    find(MAIL).find(:xpath, "..").find("button[title^='Close this tile']", visible: :all).execute_script("this.click()")
    assert_no_selector MAIL
    assert_no_selector "dialog#turbo-confirm-dialog[open]"
    assert_equal 1, @tool.mail_account.messages.drafts.where(subject: "A whole thought").count
  end

  test "a message written in the tile is sent, and its conversation opens there" do
    find("#{MAIL} .tile-page").execute_script("this.focus()")
    page.send_keys("c")
    wait_for_stimulus "recipients"

    deliveries = capture_smtp_deliveries do
      find("#{MAIL} input[data-compose-target='to']").set("ann@example.com")
      find("#{MAIL} input[name='subject']").set("Hello from a tile")
      perform_enqueued_jobs(only: SendMailJob) do
        within(MAIL) { click_on "Send" }
        assert_selector "#{MAIL} .mail-subject", text: "Hello from a tile"
      end
    end

    assert_equal [ "ann@example.com" ], deliveries.sole[:recipients]
    assert_selector MAIL, count: 1
    assert_current_path workspace_path
  end

  test "the arrows go through the conversations and never out of the mailbox" do
    find("#{MAIL} .tile-page").execute_script("this.focus()")
    %i[arrow_down arrow_down arrow_up arrow_right arrow_left arrow_up arrow_up arrow_up].each do |arrow|
      # To whatever has the keyboard, not to an element: getting to a conversation opens
      # it, which draws the list again under the key
      page.driver.browser.action.send_keys(arrow).perform
      wait_for_turbo
      # In the mailbox, or nowhere for the moment a list is drawn again: from nowhere the
      # next key goes back into the tool (workspace_controller.js#keepKeyboardInTheTool)
      inside = page.evaluate_script("document.activeElement === document.body || Boolean(document.activeElement.closest('turbo-frame.tile-frame'))")
      assert inside, "#{arrow} took the keyboard out of the mailbox"
    end
  end

  test "two mailboxes on one page each open their own folders and their own New Folder" do
    other = tools(:other_mail)
    other.collaborators.create!(user: users(:one), role: "collaborator")
    visit workspace_path
    wait_for_stimulus "workspace"
    page.execute_script("window.dispatchEvent(new CustomEvent('workspace:open', { detail: { url: arguments[0] } }))", tool_path(other))
    assert_selector "#{MAIL} .tile-page h1", text: other.name
    second = find("#{MAIL} .tile-page", text: other.name)

    within(second) { find("button[aria-label='More actions for #{other.name}']").click }
    within(second) { find(".context-menu [role=menuitem]", text: "New Folder").click }
    assert_selector "dialog#create-folder-modal-#{other.id}[open]"
    assert_no_selector "dialog#create-folder-modal-#{@tool.id}[open]"
    send_keys :escape
    assert_no_selector "dialog[open]"

    within(second) { find("button[popovertarget='mail-folder-menu-#{other.id}']").click }
    assert_selector "#mail-folder-menu-#{other.id}:popover-open"
    assert_no_selector "#mail-folder-menu-#{@tool.id}:popover-open"
  end

  test "on the mail board in a tile a card opens in the side panel and the tile address follows" do
    within("#{MAIL} .mail-view-switch") { click_on "Board" }
    assert_selector "#{MAIL} .mail-board-column", count: 5
    wait_for_stimulus "mail-board"

    find("#{MAIL} #mail-board-card-#{@message.id}").click
    assert_selector "#{MAIL} .mail-board-column", count: 5
    assert_selector "#{MAIL} .mail-board-panel .mail-subject", text: "Welcome to Dobase"
    assert_selector "#{MAIL} #mail-board-card-#{@message.id}.selected[aria-current='true']"
    assert_current_path workspace_path
    assert_db_change -> { state = WorkspaceLayout.find_by(user: users(:one))&.state.to_json.to_s; state.include?("mails/board?") && state.include?("open=#{@message.id}") }

    # Reloading the workspace reopens the tile on the board with the conversation open
    visit workspace_path
    wait_for_stimulus "workspace"
    assert_selector "#{MAIL} .mail-board-column", count: 5
    assert_selector "#{MAIL} .mail-board-panel .mail-subject", text: "Welcome to Dobase"

    # Closing the panel with x updates the tile address back to the board without leaving it
    find("#{MAIL} .mail-board-panel a[title='Close']").click
    assert_no_selector "#{MAIL} .mail-board-panel .mail-detail-header", visible: true
    assert_selector "#{MAIL} .mail-board-column", count: 5
    assert_db_change -> { !WorkspaceLayout.find_by(user: users(:one))&.state.to_json.to_s.include?("open=#{@message.id}") }
  end

  test "two mailboxes on the board side by side each open a card in their own panel" do
    other = tools(:other_mail)
    other.collaborators.create!(user: users(:one), role: "collaborator")
    theirs = mails_messages(:other_inbox)

    within("#{MAIL} .mail-view-switch") { click_on "Board" }
    assert_selector "#{MAIL} #mail-board-card-#{@message.id}"
    page.execute_script("window.dispatchEvent(new CustomEvent('workspace:open', { detail: { url: arguments[0] } }))", tool_mails_board_path(other))
    assert_selector MAIL, count: 2
    assert_selector "#{MAIL} #mail-board-card-#{theirs.id}"
    wait_for_stimulus "mail-board", "#{MAIL} .tool-layout:has(#mail-board-card-#{@message.id})"
    wait_for_stimulus "mail-board", "#{MAIL} .tool-layout:has(#mail-board-card-#{theirs.id})"
    mine = find("#{MAIL}:has(#mail-board-card-#{@message.id})")
    second = find("#{MAIL}:has(#mail-board-card-#{theirs.id})")

    within(second) { find("#mail-board-card-#{theirs.id}").click }
    within(second) do
      assert_selector ".mail-board-panel .mail-subject", text: "Board meeting invite"
      assert_selector "#mail-board-card-#{theirs.id}.selected[aria-current='true']"
    end
    within(mine) do
      assert_no_selector ".mail-board-panel .mail-detail-header", visible: :all
      assert_no_selector ".mail-board-card.selected"
    end

    within(mine) { find("#mail-board-card-#{@message.id}").click }
    within(mine) do
      assert_selector ".mail-board-panel .mail-subject", text: "Welcome to Dobase"
      assert_selector "#mail-board-card-#{@message.id}.selected[aria-current='true']"
      assert_no_selector ".mail-board-panel .mail-subject", text: "Board meeting invite"
    end
    within(second) do
      assert_selector ".mail-board-panel .mail-subject", text: "Board meeting invite"
      assert_no_selector ".mail-board-panel .mail-subject", text: "Welcome to Dobase"
    end
    assert_selector MAIL, count: 2
    assert_current_path workspace_path
  end

  private

  def beside_another_tile
    # (a room: still a frame of its own, so the mailbox is the one tile in the page)
    page.execute_script("window.dispatchEvent(new CustomEvent('workspace:open', { detail: { url: arguments[0] } }))", tool_path(tools(:my_room)))
    assert_selector "#{TILE} > iframe", count: 1
    find("#{MAIL} .tile-page").execute_script("this.focus()")
  end

  def wait_for_compose_editor
    wait_for_stimulus "compose"
    page.document.synchronize do
      raise Capybara::ExpectationNotMet unless evaluate_script("Boolean(document.querySelector('rhino-editor')?.hasInitialized)")
    end
    page.evaluate_async_script("requestAnimationFrame(() => requestAnimationFrame(arguments[0]))")
  end
end
