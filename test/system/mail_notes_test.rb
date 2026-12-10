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
end
