# frozen_string_literal: true

require "application_system_test_case"

class MailBulkSelectAllTest < ApplicationSystemTestCase
  include ActiveJob::TestHelper

  setup do
    @user = users(:one)
    @tool = tools(:my_mail)
    @account = mails_accounts(:primary)
    @account.update!(synced_folders: %w[INBOX Sent Receipts].to_json)
    35.times do |i|
      @account.messages.create!(
        message_id: "<receipt-bulk-#{i}@example.com>",
        folder: "Receipts",
        subject: "Invoice #{i}",
        from_address: "billing@stripe.com",
        sent_at: (i + 1).minutes.ago,
        read: true
      )
    end
    sign_in_as(@user)
  end

  test "selecting all on a page offers selecting every conversation in the folder and runs as a job" do
    visit tool_mails_path(@tool, folder: "Receipts")
    assert_selector ".mail-list-item", count: 30
    assert_no_selector ".mail-bulk-banner"

    find("input[aria-label='Select all conversations']").check

    assert_selector ".mail-bulk-banner", text: "All 30 on this page are selected."
    click_button "Select all 35 messages in Receipts"
    assert_selector ".mail-bulk-banner", text: "All 35 messages in Receipts are selected."

    perform_enqueued_jobs only: MailBulkActionJob do
      find("button[name='action_type'][value='archive']").click
      assert_selector ".flash-toast", text: "Updating 35 emails in the background."
    end

    assert_equal 0, @account.messages_in("Receipts").count
    assert_equal 35, @account.messages.where(folder: "Receipts", archived: true).count

    click_button "Undo"
    assert_selector ".flash-toast", text: "Undone.", wait: 20
    assert_equal 35, @account.messages_in("Receipts").count
  end

  test "selecting all matching a search runs the bulk action across every result" do
    visit tool_mails_path(@tool, q: "from:billing@stripe.com")
    assert_selector ".mail-list-item", count: 30

    find("input[aria-label='Select all conversations']").check
    click_button "Select all 35 messages matching this search"
    assert_selector ".mail-bulk-banner", text: "All 35 messages matching this search are selected."

    perform_enqueued_jobs only: MailBulkActionJob do
      find("button[name='action_type'][value='archive']").click
      assert_selector ".flash-toast", text: "Updating 35 emails in the background."
    end

    assert_equal 0, @account.messages_in("Receipts").count
  end

  test "selecting all to trash on an account without server trash asks for confirmation" do
    visit tool_mails_path(@tool, folder: "Receipts")
    find("input[aria-label='Select all conversations']").check
    click_button "Select all 35 messages in Receipts"

    find("button[name='action_type'][value='trash']").click
    assert_selector "#turbo-confirm-dialog[open]", text: "Delete 35 messages from the mail server? This server has no trash folder."
    perform_enqueued_jobs only: MailBulkActionJob do
      within("#turbo-confirm-dialog") { click_button "Delete" }
      assert_selector ".flash-toast", text: "Updating 35 emails in the background."
    end

    assert_equal 0, @account.messages_in("Receipts").count
  end
end
