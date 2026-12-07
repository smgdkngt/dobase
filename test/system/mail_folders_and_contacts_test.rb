# frozen_string_literal: true

require "application_system_test_case"

class MailFoldersAndContactsTest < ApplicationSystemTestCase
  setup do
    sign_in_as users(:one)
    @tool = tools(:my_mail)
    @account = mails_accounts(:primary)
    @account.update!(synced_folders: %w[INBOX Sent Receipts].to_json)
  end

  test "a folder is renamed from its right-click menu" do
    server = FakeImapServer.new(folders: %w[INBOX Sent Receipts])
    page.driver.browser.manage.window.resize_to(1600, 1000)
    visit tool_mails_path(@tool)

    connect_to_imap(server) do
      find(".mail-folder-rail .mail-folder-link", text: "Receipts").right_click
      find(".context-menu [role=menuitem]", text: "Rename").click

      within "dialog[open]" do
        assert_field "Folder name", with: "Receipts"
        fill_in "Folder name", with: "Invoices"
        click_on "Rename"
      end

      assert_selector ".mail-folder-rail .mail-folder-link[aria-current=page]", text: "Invoices"
    end

    assert_equal [ %w[Receipts Invoices] ], server.renamed
  end

  test "a folder is deleted from its right-click menu after asking, and the inbox has none" do
    server = FakeImapServer.new(folders: %w[INBOX Sent Receipts])
    page.driver.browser.manage.window.resize_to(1600, 1000)
    visit tool_mails_path(@tool)

    find(".mail-folder-rail .mail-folder-link", text: "Inbox").right_click
    assert_no_selector ".context-menu"

    connect_to_imap(server) do
      find(".mail-folder-rail .mail-folder-link", text: "Receipts").right_click
      find(".context-menu [role=menuitem]", text: "Delete").click

      within("dialog#turbo-confirm-dialog[open]") do
        assert_text "Delete folder \"Receipts\" and its messages on the mail server?"
        click_on "Delete"
      end

      assert_no_selector ".mail-folder-rail .mail-folder-link", text: "Receipts"
    end

    assert_equal %w[Receipts], server.deleted
  end

  test "the settings' Contacts tab changes a name and removes a contact" do
    anna = @account.contacts.create!(email_address: "anna@example.com", name: "Anna")
    bob = @account.contacts.create!(email_address: "bob@example.com", name: "Bob")

    visit edit_tool_path(@tool, tab: "contacts")

    within "#mail-contact-#{anna.id}" do
      find("input[aria-label='Name for anna@example.com']").set("Anna de Vries")
      click_on "Save"
    end
    assert_text "Contact updated."
    assert_equal "Anna de Vries", find("input[aria-label='Name for anna@example.com']").value
    assert_equal "Anna de Vries", anna.reload.name

    within("#mail-contact-#{bob.id}") { find("[title='Delete']").click }
    within("dialog#turbo-confirm-dialog[open]") { click_on "Remove" }

    assert_text "Contact removed."
    assert_no_selector "#mail-contact-#{bob.id}"
    assert_not Mails::Contact.exists?(bob.id)
  end
end
