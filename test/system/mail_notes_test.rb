# frozen_string_literal: true

require "application_system_test_case"

class MailNotesTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @tool = tools(:my_mail)
    @message = mails_messages(:inbox_read)
    sign_in_as @user
  end

  test "notes panel renders beside the conversation on wide screens, adds notes, and updates status" do
    mails_accounts(:primary).notes.create!(
      thread_key: @message.thread_key,
      user: @user,
      body: "Existing note for context"
    )

    visit tool_mail_path(@tool, @message)
    wait_for_turbo

    assert_selector "aside.mail-notes-aside", visible: true
    assert_selector ".mail-notes-aside .mail-note-body", text: "Existing note for context"

    # Panel sits to the right of the reading pane on wide screens
    aside_right_of_reader = page.evaluate_script(<<~JS)
      (() => {
        const reader = document.querySelector(".mail-message-in").getBoundingClientRect()
        const aside = document.querySelector("aside.mail-notes-aside").getBoundingClientRect()
        return aside.left >= reader.right - 2 && aside.width >= 200
      })()
    JS
    assert aside_right_of_reader, "Expected the notes panel to sit to the right of the conversation"

    within("aside.mail-notes-aside") do
      fill_in "Add a note", with: "**Picked up** by Domein Eilers\nSecond line"
      click_button "Add note"
    end

    within("aside.mail-notes-aside") do
      assert_selector ".mail-note-body strong", text: "Picked up"
      click_button "Picked up"
    end

    within("aside.mail-notes-aside") do
      assert_selector ".mail-status-segment-btn--picked_up.is-active"
    end

    within("#conversation-#{@message.id}") do
      assert_selector ".mail-list-subject-trail .badge", text: "Picked up"
      assert_no_text "Domein Eilers"
    end
  end

  test "deleting a note from its menu removes it from the panel and list" do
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

    find("#mails_note_#{note.id} .mail-note-body").right_click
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
    assert_selector "aside.mail-notes-aside .mail-notes-aside-status .mail-note-stale-hint", text: "· new reply"
    assert_selector "aside.mail-notes-aside .mail-status-segment-btn--waiting_on_other.is-active.is-stale"

    within("aside.mail-notes-aside") do
      click_button "Clear"
    end

    assert_no_selector ".mail-list-subject-trail .badge"
    assert_no_selector "aside.mail-notes-aside .mail-status-segment-btn.is-active"
    assert_selector ".mail-note", text: /cleared the status/
  end

  test "switching notes_panel off hides the panel while letting the user set and clear status in the header" do
    mails_accounts(:primary).notes.create!(
      thread_key: @message.thread_key,
      user: @user,
      body: "Kept in database",
      status: "picked_up"
    )
    mails_accounts(:primary).update!(notes_panel: false)

    visit tool_mail_path(@tool, @message)
    wait_for_turbo

    assert_no_selector "aside.mail-notes-aside"
    assert_selector ".mail-reading-head .badge", text: "Picked up"
    within("#conversation-#{@message.id}") do
      assert_selector ".mail-list-subject-trail .badge", text: "Picked up"
      assert_no_text "Kept in database"
    end

    # Change status from the header status picker
    find(".mail-list-status-picker .mail-board-status-trigger").click
    within("#mail-status-menu-#{@tool.id}") do
      click_button "Waiting on us"
    end
    wait_for_turbo

    assert_selector ".mail-list-status-picker .mail-board-status-trigger", text: "Waiting on us"
    assert_selector ".mail-reading-head .badge", text: "Waiting on us"
    assert_selector "#conversation-#{@message.id} .mail-list-subject-trail .badge", text: "Waiting on us"

    # Clear status from the header status picker
    find(".mail-list-status-picker .mail-board-status-trigger").click
    within("#mail-status-menu-#{@tool.id}") do
      click_button "Clear"
    end
    wait_for_turbo

    assert_selector ".mail-list-status-picker .mail-board-status-trigger", text: "Status"
    assert_no_selector ".mail-reading-head .badge"
    assert_no_selector "#conversation-#{@message.id} .mail-list-subject-trail .badge"
  end

  test "on a narrow screen notes open in a bottom sheet over the conversation" do
    mails_accounts(:primary).notes.create!(
      thread_key: @message.thread_key,
      user: @user,
      body: "Mobile note",
      status: "waiting_on_us"
    )
    page.current_window.resize_to(390, 844)

    visit tool_mail_path(@tool, @message)
    wait_for_turbo
    wait_for_stimulus "mail-notes-sheet", "aside.mail-notes-aside"

    assert_no_selector ".mail-notes-drawer-toggle", visible: true
    assert_no_selector "aside.mail-notes-aside", visible: true
    assert_selector ".mail-reading-head .badge", text: "Waiting on us", visible: true
    assert_selector ".mail-notes-open-btn .mail-notes-open-count", text: "1", visible: true

    reader_top_before = page.evaluate_script("document.querySelector('.mail-message-in').getBoundingClientRect().top")

    find(".mail-notes-open-btn").click
    assert_selector "aside.mail-notes-aside:popover-open", visible: true
    assert_selector "aside.mail-notes-aside .mail-note-body", text: "Mobile note"

    reader_top_after = page.evaluate_script("document.querySelector('.mail-message-in').getBoundingClientRect().top")
    assert_in_delta reader_top_before, reader_top_after, 1.0, "Expected the notes sheet to overlay without shifting the conversation"

    find("aside.mail-notes-aside .mail-notes-sheet-close").click
    assert_no_selector "aside.mail-notes-aside:popover-open"
    assert_selector "#mail-notes-open-#{@tool.id}:focus"
  ensure
    page.current_window.resize_to(1400, 1400)
  end

  test "many notes scroll inside the panel, the page and the add field stay put" do
    40.times do |i|
      mails_accounts(:primary).notes.create!(
        thread_key: @message.thread_key,
        user: @user,
        body: "Note number #{i} with enough words to take up a line or two in the panel",
        created_at: (40 - i).minutes.ago
      )
    end

    visit tool_mail_path(@tool, @message)
    wait_for_turbo
    assert_selector ".mail-notes-aside .mail-note-body", text: "Note number 39"

    sizes = page.evaluate_script(<<~JS)
      (() => {
        const scroller = document.querySelector(".mail-notes-aside-scroll")
        const field = document.querySelector(".mail-notes-aside-form").getBoundingClientRect()
        return {
          scrolls: scroller.scrollHeight > scroller.clientHeight,
          overflow: getComputedStyle(scroller).overflowY,
          page: document.scrollingElement.scrollHeight <= window.innerHeight,
          field: field.bottom <= window.innerHeight
        }
      })()
    JS
    assert sizes["scrolls"], "the notes don't overflow their scroller"
    assert_includes %w[auto scroll], sizes["overflow"]
    assert sizes["page"], "the page itself scrolls"
    assert sizes["field"], "the add field is pushed out of sight"
  end

  test "many notes scroll inside the bottom sheet on a phone without exceeding 85dvh" do
    30.times do |i|
      mails_accounts(:primary).notes.create!(
        thread_key: @message.thread_key,
        user: @user,
        body: "Note number #{i} with enough words to take up a line or two in the sheet",
        created_at: (30 - i).minutes.ago
      )
    end
    page.current_window.resize_to(390, 844)

    visit tool_mail_path(@tool, @message)
    wait_for_turbo
    wait_for_stimulus "mail-notes-sheet", "aside.mail-notes-aside"

    find(".mail-notes-open-btn").click
    assert_selector "aside.mail-notes-aside:popover-open", visible: true
    assert_selector "aside.mail-notes-aside .mail-note-body", text: "Note number 29"

    sizes = page.evaluate_script(<<~JS)
      (() => {
        const sheet = document.querySelector("aside.mail-notes-aside").getBoundingClientRect()
        const scroller = document.querySelector(".mail-notes-aside-scroll")
        const field = document.querySelector(".mail-notes-aside-form").getBoundingClientRect()
        return {
          scrolls: scroller.scrollHeight > scroller.clientHeight,
          overflow: getComputedStyle(scroller).overflowY,
          fieldInView: field.top >= sheet.top && field.bottom <= window.innerHeight + 1 && field.bottom <= sheet.bottom + 1,
          sheetHeight: sheet.height,
          maxHeight: window.innerHeight * 0.85
        }
      })()
    JS
    assert sizes["scrolls"], "the notes list should scroll inside the sheet"
    assert_includes %w[auto scroll], sizes["overflow"]
    assert sizes["fieldInView"], "the add note form should stay visible inside the sheet"
    assert_operator sizes["sheetHeight"], :<=, sizes["maxHeight"] + 1, "the sheet must not exceed 85dvh"
  ensure
    page.current_window.resize_to(1400, 1400)
  end
end
