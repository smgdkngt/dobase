# frozen_string_literal: true

require "application_system_test_case"

class MailNotesTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @tool = tools(:my_mail)
    @message = mails_messages(:inbox_read)
    sign_in_as @user
  end

  test "adding a note shows it in the conversation with its status chip and in the list" do
    visit tool_mail_path(@tool, @message)
    wait_for_turbo

    within(".mail-notes") do
      fill_in "Add a note", with: "**Picked up** by Domein Eilers\nSecond line"
      select "Picked up", from: "Status"
      click_button "Add note"
    end

    within(".mail-notes") do
      assert_selector ".mail-note-body strong", text: "Picked up"
      assert_selector ".mail-note .badge", text: "Picked up"
    end
    assert_selector ".mail-reading-head .badge", text: "Picked up"

    within("#conversation-#{@message.id}") do
      assert_selector ".mail-list-note .badge", text: "Picked up"
      assert_selector ".mail-list-note-text", text: "Picked up by Domein Eilers"
    end
  end

  test "deleting a note from its menu removes it from the conversation and list" do
    note = mails_accounts(:primary).notes.create!(
      thread_key: @message.thread_key,
      user: @user,
      body: "Temporary status note",
      status: "waiting_on_us"
    )

    visit tool_mail_path(@tool, @message)
    wait_for_turbo

    assert_selector "#mails_note_#{note.id}", text: "Temporary status note"
    assert_selector "#conversation-#{@message.id} .mail-list-note .badge", text: "Waiting on us"

    find("#mails_note_#{note.id} button[title='Note actions']").click
    find("[role=menuitem]", text: "Delete note").click
    within("dialog#turbo-confirm-dialog[open]") do
      assert_text "Delete this note?"
      click_on "Delete"
    end

    assert_no_selector "#mails_note_#{note.id}"
    assert_no_selector "#conversation-#{@message.id} .mail-list-note"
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

    assert_selector ".mail-reading-head .mail-note-status.is-stale .badge-muted", text: "Waiting on other"
    assert_selector ".mail-reading-head .mail-note-stale-hint", text: "· new reply"

    within(".mail-notes") do
      fill_in "Add a note", with: "Back in triage"
      select "Clear status", from: "Status"
      click_button "Add note"
    end

    assert_no_selector ".mail-reading-head .badge"
    assert_selector ".mail-note .badge", text: "Status cleared"
  end
end
