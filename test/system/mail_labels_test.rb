# frozen_string_literal: true

require "application_system_test_case"

class MailLabelsTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @tool = tools(:my_mail)
    @account = mails_accounts(:primary)
    @message = mails_messages(:inbox_read)
    @other_message = mails_messages(:inbox_unread)
    sign_in_as @user
  end

  test "adding a label from the more menu shows chips in the conversation and list and filters on click" do
    visit tool_mail_path(@tool, @message)
    wait_for_turbo

    find(".mail-detail-more button[title='More actions']").click
    find("[role=menuitem]", text: "Labels…").click

    within("dialog#mail-labels-modal-#{@tool.id}[open]") do
      fill_in "New label", with: "Needs review"
      click_button "Add"
      assert_selector "label.mail-label-option", text: "Needs review"
      assert find("label.mail-label-option input[type='checkbox'][value='Needs review']").checked?
      click_button "Done"
    end

    assert_selector ".mail-reading-labels a.mail-label-chip", text: "Needs review"
    within("#conversation-#{@message.id}") do
      assert_selector ".mail-list-note a.mail-label-list-chip", text: "Needs review"
    end

    # Clicking the label chip link in the list filters the mailbox by label:
    find("#conversation-#{@message.id} .mail-list-note a.mail-label-list-chip", text: "Needs review").click
    wait_for_turbo

    assert_selector "[id^='conversation-']", text: /weekly report/i
    assert_selector "[id^='conversation-']", text: @message.normalized_subject.delete_prefix("Your ").capitalize
    assert_selector "[id^='conversation-'] a.mail-label-list-chip", text: "Needs review"
    assert_no_selector "[id^='conversation-']", text: @other_message.subject
    assert_equal 'label:"Needs review"', find(".mail-search input[name='q']").value
  end

  test "toggling an existing label off removes it from the conversation and list" do
    @account.add_label(@message, "Finance")

    visit tool_mail_path(@tool, @message)
    wait_for_turbo

    assert_selector ".mail-reading-labels a.mail-label-chip", text: "Finance"

    find(".mail-detail-more button[title='More actions']").click
    find("[role=menuitem]", text: "Labels…").click

    within("dialog#mail-labels-modal-#{@tool.id}[open]") do
      uncheck "Finance"
      click_button "Done"
    end

    assert_no_selector ".mail-reading-labels a.mail-label-chip", text: "Finance"
    assert_no_selector "#conversation-#{@message.id} .mail-label-list-chip", text: "Finance"
  end
end
