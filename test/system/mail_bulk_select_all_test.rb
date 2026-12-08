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

    start_selecting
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

    start_selecting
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
    start_selecting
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

  test "conversations are picked with Shift or Ctrl and a click, the space bar or Select, and Escape lets go" do
    visit tool_mails_path(@tool, folder: "Receipts")
    wait_for_stimulus "mail-bulk"
    assert_no_selector ".mail-list-checkbox", visible: true

    rows = all(".mail-list-item a", minimum: 4)
    rows[0].click(:shift)
    rows[2].click(:shift)
    assert_selector ".mail-list-item[data-picked]", count: 3
    assert_selector "button[name='action_type'][value='archive']", visible: true
    rows[3].click(:control)
    assert_selector ".mail-list-item[data-picked]", count: 4
    assert_selector "[role=status]", text: "4 selected", visible: :all
    assert_no_selector ".mail-subject"

    find("body").send_keys(:escape)
    assert_no_selector "#bulk-form[data-selecting]"
    assert_no_selector ".mail-list-item[data-picked]"

    link = all(".mail-list-item a", minimum: 4)[1]
    link.send_keys(" ")
    assert_selector ".mail-list-item[data-picked]", count: 1
    link.send_keys(" ")
    assert_no_selector "#bulk-form[data-selecting]"

    start_selecting
    assert_selector ".mail-list-checkbox", visible: true, minimum: 30
    within(".mail-bulk-bar") { click_button "Done" }
    assert_no_selector "#bulk-form[data-selecting]"
  end

  test "on a phone a long press gives a conversation's menu, whose Select starts picking with it" do
    page.driver.browser.manage.window.resize_to(390, 844)
    visit tool_mails_path(@tool, folder: "Receipts")
    wait_for_stimulus "mail-bulk"

    row = all(".mail-list-item a", minimum: 2)[1]
    row.execute_script(<<~JS)
      const { left, top } = this.getBoundingClientRect()
      this.dispatchEvent(new MouseEvent("contextmenu", { bubbles: true, cancelable: true, clientX: left + 20, clientY: top + 10 }))
    JS
    assert_selector ".context-menu [role=menuitem]", text: "Reply"
    find(".context-menu [role=menuitem]", text: /\ASelect/).click

    assert_selector "#bulk-form[data-selecting]"
    assert_selector ".mail-list-item[data-picked]", count: 1
    assert all(".mail-list-checkbox")[1].checked?
    assert_selector "button[name='action_type'][value='archive']", visible: true
    assert_no_selector ".mail-subject"

    row.execute_script(<<~JS)
      const { left, top } = this.getBoundingClientRect()
      this.dispatchEvent(new MouseEvent("contextmenu", { bubbles: true, cancelable: true, clientX: left + 20, clientY: top + 10 }))
    JS
    find(".context-menu [role=menuitem]", text: /\ASelect/).click
    assert_selector "#bulk-form[data-selecting]"
    assert_selector ".mail-list-item[data-picked]", count: 1
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  private

  def start_selecting
    find(".mail-topbar .tool-topbar-more button").click
    find("[role=menuitem]", exact_text: "Select").click
    assert_selector "#bulk-form[data-selecting]"
  end
end
