# frozen_string_literal: true

require "application_system_test_case"
require "net/http"

class MailNotesTest < ApplicationSystemTestCase
  LIVE = "Stimulus.getControllerForElementAndIdentifier(document.querySelector('main'), 'live')"

  setup do
    @user = users(:one)
    @tool = tools(:my_mail)
    @message = mails_messages(:inbox_read)
    sign_in_as @user
  end

  test "notes render inline in chronological order, Note button opens inline composer, and header picker sets status" do
    sent = mails_messages(:sent_message)
    between_note = mails_accounts(:primary).notes.create!(
      thread_key: @message.thread_key,
      user: @user,
      body: "Existing note for context",
      created_at: @message.sent_at + 30.minutes
    )

    visit tool_mail_path(@tool, @message)
    wait_for_turbo
    wait_for_stimulus "mail-note-composer"

    assert_no_selector "aside.mail-notes-aside"
    assert_no_selector ".mail-notes-open-btn"
    assert_selector ".mail-thread #mails_note_#{between_note.id} .mail-message-snippet", text: "Existing note for context"

    order = page.evaluate_script("Array.from(document.querySelectorAll('.mail-thread > *')).map((el) => el.id)")
    assert_equal [ "mail-message-#{@message.id}", "mails_note_#{between_note.id}", "mail-message-#{sent.id}" ], order

    assert_no_selector "#mail-note-composer-#{@tool.id}-#{@message.id}", visible: true
    find(".mail-reply-note").click
    assert_selector "#mail-note-composer-#{@tool.id}-#{@message.id}", visible: true
    assert_selector "#mail-note-body-#{@tool.id}:focus"

    page.send_keys(:escape)
    assert_no_selector "#mail-note-composer-#{@tool.id}-#{@message.id}", visible: true
    assert_selector ".mail-reply-note:focus"

    find(".mail-reply-note").click
    within("#mail-note-composer-#{@tool.id}-#{@message.id}") do
      fill_in "Add a note", with: "**Picked up** by Domein Eilers\nSecond line"
      click_button "Save"
    end
    wait_for_turbo

    assert_no_selector "#mail-note-composer-#{@tool.id}-#{@message.id}", visible: true
    find(".mail-thread .mail-note--body .mail-message-toggle", text: "Picked up by Domein Eilers").click
    assert_selector ".mail-thread .mail-note--body .mail-note-body strong", text: "Picked up"

    find(".mail-list-status-picker .mail-board-status-trigger").click
    within("#mail-status-menu-#{@tool.id}") do
      click_button "Picked up"
    end
    wait_for_turbo

    assert_selector ".mail-list-status-picker .mail-board-status-trigger", text: "Picked up"
    assert_selector ".mail-reading-head .badge", text: "Picked up"
    assert_selector ".mail-thread .mail-note--status", text: /set the status to\s+Picked up/

    within("#conversation-#{@message.id}") do
      assert_selector ".mail-list-subject-trail .badge", text: "Picked up"
      assert_no_text "Domein Eilers"
    end
  end

  test "deleting a note from its context menu removes it from the thread and updates status" do
    note = mails_accounts(:primary).notes.create!(
      thread_key: @message.thread_key,
      user: @user,
      body: "Temporary status note",
      status: "waiting_on_us"
    )

    visit tool_mail_path(@tool, @message)
    wait_for_turbo

    assert_selector "#mails_note_#{note.id}", text: "Temporary status note"
    assert_selector "#conversation-#{@message.id} .mail-list-subject-trail .badge", text: "Waiting on us"

    find("#mails_note_#{note.id} .mail-message-toggle").right_click
    find("[role=menuitem]", text: "Delete note").click
    within("dialog#turbo-confirm-dialog[open]") do
      assert_text "Delete this note?"
      click_on "Delete"
    end

    assert_no_selector "#mails_note_#{note.id}"
    assert_no_selector "#conversation-#{@message.id} .mail-list-subject-trail .badge"
  end

  test "clearing status removes the chip and a newer reply marks an active status stale" do
    mails_accounts(:primary).notes.create!(
      thread_key: @message.thread_key,
      user: @user,
      body: "Waiting for reply",
      status: "waiting_on_other",
      created_at: 30.minutes.ago
    )
    mails_accounts(:primary).messages.create!(
      message_id: "<system-reply@example.com>",
      thread_id: @message.thread_id,
      folder: "INBOX",
      from_address: "reports@example.com",
      from_name: "Reports Bot",
      subject: "Re: Your weekly report",
      body_plain: "Here is the update.",
      sent_at: 5.minutes.ago
    )

    visit tool_mail_path(@tool, @message)
    wait_for_turbo

    assert_selector ".mail-list-subject-trail .mail-note-status.is-stale .badge-muted", text: "Waiting on other"
    assert_selector ".mail-reading-head .mail-note-status.is-stale .badge-muted", text: "Waiting on other"
    assert_selector ".mail-reading-head .mail-note-stale-hint", text: "· new reply"

    find(".mail-list-status-picker .mail-board-status-trigger").click
    within("#mail-status-menu-#{@tool.id}") do
      click_button "Clear"
    end
    wait_for_turbo

    assert_no_selector ".mail-list-subject-trail .badge"
    assert_no_selector ".mail-reading-head .badge"
    assert_selector ".mail-list-status-picker .mail-board-status-trigger", text: "Status"
    assert_selector ".mail-thread .mail-note--status", text: /cleared the status/
  end

  test "switching notes_panel off hides thread notes and Note button while keeping header status picker" do
    mails_accounts(:primary).notes.create!(
      thread_key: @message.thread_key,
      user: @user,
      body: "Kept in database",
      status: "picked_up"
    )
    mails_accounts(:primary).update!(notes_panel: false)

    visit tool_mail_path(@tool, @message)
    wait_for_turbo

    assert_no_selector ".mail-thread .mail-note"
    assert_no_selector ".mail-reply-note"
    assert_no_selector "#mail-note-composer-#{@tool.id}-#{@message.id}", visible: :all
    assert_selector ".mail-reading-head .badge", text: "Picked up"
    within("#conversation-#{@message.id}") do
      assert_selector ".mail-list-subject-trail .badge", text: "Picked up"
      assert_no_text "Kept in database"
    end

    find(".mail-list-status-picker .mail-board-status-trigger").click
    within("#mail-status-menu-#{@tool.id}") do
      click_button "Waiting on us"
    end
    wait_for_turbo

    assert_selector ".mail-list-status-picker .mail-board-status-trigger", text: "Waiting on us"
    assert_selector ".mail-reading-head .badge", text: "Waiting on us"
    assert_selector "#conversation-#{@message.id} .mail-list-subject-trail .badge", text: "Waiting on us"

    find(".mail-list-status-picker .mail-board-status-trigger").click
    within("#mail-status-menu-#{@tool.id}") do
      click_button "Clear"
    end
    wait_for_turbo

    assert_selector ".mail-list-status-picker .mail-board-status-trigger", text: "Status"
    assert_no_selector ".mail-reading-head .badge"
    assert_no_selector "#conversation-#{@message.id} .mail-list-subject-trail .badge"
  end

  test "on a 390px phone notes show inline in the thread and the Note button adds a note" do
    mails_accounts(:primary).notes.create!(
      thread_key: @message.thread_key,
      user: @user,
      body: "Mobile note",
      status: "waiting_on_us"
    )
    page.current_window.resize_to(390, 844)

    visit tool_mail_path(@tool, @message)
    wait_for_turbo
    wait_for_stimulus "mail-note-composer"

    assert_no_selector "aside.mail-notes-aside"
    assert_no_selector ".mail-notes-open-btn"
    assert_selector ".mail-reading-head .badge", text: "Waiting on us", visible: true
    assert_selector ".mail-thread .mail-note--body .mail-message-snippet", text: "Mobile note"

    find(".mail-reply-note").click
    assert_selector "#mail-note-composer-#{@tool.id}-#{@message.id}", visible: true
    within("#mail-note-composer-#{@tool.id}-#{@message.id}") do
      fill_in "Add a note", with: "Added from phone"
      click_button "Save"
    end
    wait_for_turbo

    assert_no_selector "#mail-note-composer-#{@tool.id}-#{@message.id}", visible: true
    assert_selector ".mail-thread .mail-note--body .mail-message-snippet", text: "Added from phone"
  ensure
    page.current_window.resize_to(1400, 1400)
  end

  test "an open inline note composer with unsent text holds back live updates until closed" do
    visit tool_mail_path(@tool, @message)
    wait_for_turbo
    wait_for_stimulus "mail-note-composer"
    wait_for_stimulus "live", "main"
    page.document.synchronize do
      raise Capybara::ExpectationNotMet unless page.evaluate_script(
        "Stimulus.getControllerForElementAndIdentifier(document.querySelector('main'), 'presence')?.listening === true")
    end

    find(".mail-reply-note").click
    find("#mail-note-body-#{@tool.id}").set("Half-written internal note")
    page.execute_script("document.activeElement.blur()")

    token = @user.access_tokens.create!(name: "Terminal", permission: "write").token
    uri = URI.join(page.server_url, tool_mail_notes_path(@tool, @message))
    request = Net::HTTP::Post.new(uri,
      "Authorization" => "Bearer #{token}", "Accept" => "application/json", "Content-Type" => "application/json")
    request.body = { body: "Arrived from CLI", status: "picked_up" }.to_json
    response = Net::HTTP.start(uri.host, uri.port) { |http| http.request(request) }
    assert_operator response.code.to_i, :<, 300

    page.document.synchronize do
      raise Capybara::ExpectationNotMet unless page.evaluate_script("#{LIVE}.refresher.behind")
    end
    assert_selector "#mail-note-composer-#{@tool.id}-#{@message.id}", visible: true
    assert_equal "Half-written internal note", find("#mail-note-body-#{@tool.id}").value
    assert_no_selector ".mail-thread .mail-message-snippet", text: "Arrived from CLI"
    assert page.evaluate_script(
      "Stimulus.getControllerForElementAndIdentifier(document.querySelector(\"[data-controller~='mail-refresh']\"), 'mail-refresh').busy"),
      "The mailbox's own refresh would draw over the half-written note"

    within("#mail-note-composer-#{@tool.id}-#{@message.id}") { click_button "Cancel" }
    assert_no_selector "#mail-note-composer-#{@tool.id}-#{@message.id}", visible: true
    assert_selector ".mail-thread .mail-message-snippet", text: "Arrived from CLI"
  end

  test "a half-written note stays open with its text and caret when a status is picked in the header" do
    composer = "#mail-note-composer-#{@tool.id}-#{@message.id}"
    field = "mail-note-body-#{@tool.id}"

    visit tool_mail_path(@tool, @message)
    wait_for_turbo
    wait_for_stimulus "mail-note-composer"

    find(".mail-reply-note").click
    find("##{field}").set("Half-written internal note")
    page.execute_script("document.getElementById('#{field}').setSelectionRange(4, 4)")

    find(".mail-list-status-picker .mail-board-status-trigger").click
    within("#mail-status-menu-#{@tool.id}") do
      click_button "Waiting on us"
    end
    wait_for_turbo

    assert_selector ".mail-list-status-picker .mail-board-status-trigger", text: "Waiting on us"
    assert_selector ".mail-reading-head .badge", text: "Waiting on us"
    assert_selector ".mail-thread .mail-note--status", text: /set the status to\s+Waiting on us/
    assert_selector composer, visible: true
    assert_equal "Half-written internal note", find("##{field}").value
    assert_equal 4, page.evaluate_script("document.getElementById('#{field}').selectionStart")
    assert_selector ".mail-reply-note[aria-expanded='true']"

    within(composer) { click_button "Save" }
    wait_for_turbo

    assert_no_selector composer, visible: true
    assert_selector ".mail-thread .mail-note--body .mail-message-snippet", text: "Half-written internal note"
    assert_equal "", find("##{field}", visible: :all).value
  end

  test "a half-written note stays with its conversation and is not carried into another one" do
    other = mails_messages(:inbox_unread)
    field = "mail-note-body-#{@tool.id}"

    visit tool_mail_path(@tool, @message)
    wait_for_turbo
    wait_for_stimulus "mail-note-composer"

    find(".mail-reply-note").click
    find("##{field}").set("Note for the weekly report")

    find(".mail-list-item", text: other.subject).click
    assert_selector ".mail-reading", text: other.subject

    assert_no_selector "#mail-note-composer-#{@tool.id}-#{other.id}", visible: true
    assert_equal "", find("##{field}", visible: :all).value
    assert_selector ".mail-reply-note[aria-expanded='false']"

    find(".mail-list-item", text: @message.subject).click
    assert_selector ".mail-reading", text: @message.subject

    assert_no_selector "#mail-note-composer-#{@tool.id}-#{@message.id}", visible: true
    assert_equal "", find("##{field}", visible: :all).value
  end

  test "a note typed on after one status change is what the next status change keeps" do
    composer = "#mail-note-composer-#{@tool.id}-#{@message.id}"
    field = "mail-note-body-#{@tool.id}"

    visit tool_mail_path(@tool, @message)
    wait_for_turbo
    wait_for_stimulus "mail-note-composer"

    find(".mail-reply-note").click
    find("##{field}").set("First")
    find(".mail-list-status-picker .mail-board-status-trigger").click
    within("#mail-status-menu-#{@tool.id}") { click_button "Waiting on us" }
    assert_selector ".mail-list-status-picker .mail-board-status-trigger", text: "Waiting on us"

    find("##{field}").set("First, then more")
    find(".mail-list-status-picker .mail-board-status-trigger").click
    within("#mail-status-menu-#{@tool.id}") { click_button "Picked up" }
    assert_selector ".mail-list-status-picker .mail-board-status-trigger", text: "Picked up"

    assert_selector composer, visible: true
    assert_equal "First, then more", find("##{field}").value
  end

  test "going back to a conversation left with a note open shows the note closed and empty" do
    other = mails_messages(:inbox_unread)
    composer = "#mail-note-composer-#{@tool.id}-#{@message.id}"
    field = "mail-note-body-#{@tool.id}"

    visit tool_mail_path(@tool, @message)
    wait_for_turbo
    wait_for_stimulus "mail-note-composer"

    find(".mail-reply-note").click
    find("##{field}").set("Left behind")

    find(".mail-list-item", text: other.subject).click
    assert_selector ".mail-reading", text: other.subject

    page.go_back
    assert_selector ".mail-reading", text: @message.subject

    assert_no_selector composer, visible: true
    assert_no_selector "#{composer}[data-live-busy]", visible: :all
    assert_equal "", find("##{field}", visible: :all).value
    assert_selector ".mail-reply-note[aria-expanded='false']"
  end
end
