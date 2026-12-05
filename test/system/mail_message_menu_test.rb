# frozen_string_literal: true

require "application_system_test_case"

# An open message's own menu (the ⋯ beside it, or a right click): answering that message,
# printing it, its original and its attachments in the Files
class MailMessageMenuTest < ApplicationSystemTestCase
  setup do
    @tool = tools(:my_mail)
    sign_in_as(users(:one))
    @first = mails_messages(:inbox_unread)
    @first.attachments.create!(filename: "contract.pdf", content_type: "application/pdf", file_size: 3)
      .file.attach(io: StringIO.new("PDF"), filename: "contract.pdf", content_type: "application/pdf")
    @last = @first.account.messages.create!(subject: "Re: Welcome to Dobase", from_address: "testuser@example.com", from_name: "Test User",
      folder: "INBOX", message_id: "<reply-001@example.com>", in_reply_to: @first.message_id, thread_id: @first.thread_id,
      sent_at: Time.current, to_addresses: '["sender@example.com"]', body_plain: "Thanks", read: true)
  end

  test "the first message of a conversation is forwarded from its own menu, not the last one" do
    visit tool_mail_path(@tool, @last)

    toggle = find("#mail-message-#{@first.id} .mail-message-toggle")
    toggle.click if toggle["aria-expanded"] == "false"
    assert_selector "#mail-message-#{@first.id} .mail-message-toggle[aria-expanded='true']"
    within("#mail-message-#{@first.id}") { find("[data-action='context-menu#show']").click }
    find(".context-menu [role=menuitem]", text: "Forward").click

    assert_field "subject", with: "Fwd: Welcome to Dobase"
    assert_text "contract.pdf"
  end

  test "a right click on a message offers its menu, and the original opens in a dialog" do
    raw = "From: sender@example.com\r\nSubject: Welcome to Dobase\r\n\r\nWelcome!\r\n"

    connect_to_imap(FakeImapServer.new(messages: { [ "INBOX", @first.uid ] => raw })) do
      visit tool_mail_path(@tool, @last)

      find("#mail-message-#{@first.id} .mail-message-from").right_click
      assert_selector ".context-menu [role=menuitem]", text: "Reply"
      assert_selector ".context-menu [role=menuitem]", text: "Print"
      find(".context-menu [role=menuitem]", text: "Show original").click

      within "dialog#mail-original-dialog-#{@tool.id}[open]" do
        assert_selector "pre.mail-original-source", text: "Subject: Welcome to Dobase"
        assert_link "Download .eml"
        find("[title='Close']").click
      end
      assert_no_selector "dialog#mail-original-dialog-#{@tool.id}[open]"
    end
  end

  test "a message's attachments are saved to a Files tool chosen from its menu" do
    files = tools(:my_files)
    visit tool_mail_path(@tool, @last)

    toggle = find("#mail-message-#{@first.id} .mail-message-toggle")
    toggle.click if toggle["aria-expanded"] == "false"
    assert_selector "#mail-message-#{@first.id} .mail-message-toggle[aria-expanded='true']"
    within("#mail-message-#{@first.id}") { find("[data-action='context-menu#show']").click }
    find(".context-menu [role=menuitem]", text: "Save attachments to Files").click

    within "dialog#save-attachments-modal-#{@tool.id}[open]" do
      assert_text "contract.pdf"
      find("[data-mail-save-attachments-target=choice]", text: files.name).click
    end

    assert_text "Saved 1 attachment to #{files.name}"
    assert_no_selector "dialog#save-attachments-modal-#{@tool.id}[open]"
    assert_equal "contract.pdf", files.file_items.order(:id).last.name
  end

  test "print opens the message on a page of its own" do
    visit tool_mail_path(@tool, @last)

    within("#mail-message-#{@last.id}") { find("[data-action='context-menu#show']").click }
    new_window = window_opened_by { find(".context-menu [role=menuitem]", text: "Print").click }

    within_window new_window do
      assert_selector "h1.mail-print-subject", text: "Welcome to Dobase"
      assert_button "Print"
    end
  ensure
    new_window&.close
  end
end
