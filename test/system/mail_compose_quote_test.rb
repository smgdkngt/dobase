# frozen_string_literal: true

require "application_system_test_case"

class MailComposeQuoteTest < ApplicationSystemTestCase
  include ActiveJob::TestHelper

  setup do
    @user = users(:one)
    @tool = tools(:my_mail)
    @account = @tool.mail_account
    sign_in_as(@user)
  end

  test "removing a quote shows the closed answered mail at once, and quoting it after all restores it for sending" do
    original = mails_messages(:inbox_read)
    original.update!(body_html: "<p>Lunch on Friday?</p>")

    visit new_tool_mail_path(@tool, reply_to: original.id)
    wait_for_compose_editor

    find(".compose-quote-toggle").click
    within_frame(find(".compose-quote iframe")) do
      assert_text "Lunch on Friday?"
    end

    click_on "Remove quote"

    assert_no_selector ".compose-quote"
    assert_equal "", find("input[name='quoted_message_id']", visible: :hidden).value
    assert_selector "details.compose-answered:not([open]) summary", text: "In reply to Reports Bot"
    assert_selector "details.compose-answered summary .badge", text: "Not sent along"
    assert_button "Quote it after all"

    find("details.compose-answered summary").click
    within_frame(find("details.compose-answered[open] iframe")) { assert_text "Lunch on Friday?" }
    assert_operator find("details.compose-answered iframe").evaluate_script("this.getBoundingClientRect().height"), :>, 20

    click_on "Quote it after all"

    assert_no_selector ".compose-answered"
    assert_selector "details.compose-quote[open]"
    assert_equal original.id.to_s, find("input[name='quoted_message_id']", visible: :hidden).value
    wait_for_quote_editable
    within_frame(find(".compose-quote iframe")) do
      assert_text "wrote:"
      assert_text "Lunch on Friday?"
    end

    deliveries = capture_smtp_deliveries do
      perform_enqueued_jobs(only: SendMailJob) do
        click_on "Send"
        assert_selector ".mail-detail-header"
      end
    end

    assert_match "Lunch on Friday?", deliveries.sole[:message]
  end

  test "opening a reply draft without a quote and quoting it after all restores the editable quote" do
    original = mails_messages(:inbox_unread)
    original.update!(body_html: "<p>Lunch on Friday?</p><p>The door code is 4711</p>")
    draft = @account.new_draft(
      to_addresses: [ "sender@example.com" ].to_json,
      subject: "Re: Welcome to Dobase",
      body_html: "<p>See you there</p>",
      in_reply_to: original.message_id
    )
    draft.save!

    visit new_tool_mail_path(@tool, draft_id: draft.id)
    wait_for_compose_editor

    assert_selector "details.compose-answered:not([open]) summary", text: "In reply to Friendly Sender"
    assert_no_selector ".compose-quote"
    assert_no_selector "input[name='quoted_message_id']", visible: :hidden

    click_on "Quote it after all"

    assert_no_selector ".compose-answered"
    assert_selector "details.compose-quote[open]"
    assert_equal original.id.to_s, find("input[name='quoted_message_id']", visible: :hidden).value
    wait_for_quote_editable
    within_frame(find(".compose-quote iframe")) do
      assert_text "Lunch on Friday?"
      assert_text "The door code is 4711"
    end

    dismiss_confirm("You have an unsent message. Discard it?") { click_on "Project Board" }

    take_out_of_quote "The door code is 4711"
    click_on "Save Draft"
    assert_text "Draft saved."

    draft.reload
    assert_equal original, draft.quoted_message
    assert_match "Lunch on Friday?", draft.quote_html
    assert_no_match "4711", draft.quote_html

    wait_for_compose_editor
    click_on "Remove quote"
    assert_selector "details.compose-answered:not([open]) summary", text: "In reply to Friendly Sender"

    click_on "Save Draft"
    assert_db_change(-> { draft.reload.quoted_message.nil? && draft.quote_html.nil? })
  end

  test "removing an edited quote and quoting it after all clears quote_html and autosaves both changes" do
    original = mails_messages(:inbox_read)
    original.update!(body_html: "<p>Lunch on Friday?</p><p>Full original text</p>")
    draft = @account.new_draft(
      to_addresses: [ "reports@example.com" ].to_json,
      subject: "Re: Your weekly report",
      body_html: "<p>Thanks</p>",
      in_reply_to: original.message_id,
      quoted_message: original,
      quote_html: "<p>Trimmed quote</p>"
    )
    draft.save!

    visit new_tool_mail_path(@tool, draft_id: draft.id)
    wait_for_compose_editor
    use_autosave(500)

    assert_selector "details.compose-quote[open]"
    click_on "Remove quote"

    assert_selector "details.compose-answered:not([open]) summary", text: "In reply to Reports Bot"
    assert_db_change(-> { draft.reload.quoted_message_id.nil? && draft.quote_html.nil? }, timeout: 10)
    assert_selector "[data-compose-target='saveStatus']", text: /\ASaved \d{1,2}:\d{2}/, wait: 10

    click_on "Quote it after all"

    assert_selector "details.compose-quote[open]"
    assert_no_selector "input[name='quote_html']", visible: :hidden
    wait_for_quote_editable
    within_frame(find(".compose-quote iframe")) do
      assert_text "Full original text"
      assert_no_text "Trimmed quote"
    end
    assert_db_change(-> { draft.reload.quoted_message_id == original.id && draft.quote_html.nil? }, timeout: 10)
  end

  test "removing the quote on a forward does not show the answered mail block" do
    original = mails_messages(:inbox_read)
    original.update!(body_html: "<p>Forwarded content</p>")

    visit new_tool_mail_path(@tool, forward: original.id)
    wait_for_compose_editor

    find(".compose-quote-toggle").click
    click_on "Remove quote"

    assert_no_selector ".compose-quote"
    assert_equal "", find("input[name='quoted_message_id']", visible: :hidden).value
    assert_no_selector ".compose-answered"
    assert_no_button "Quote it after all"
  end

  private

  def use_autosave(ms)
    execute_script("document.querySelector('form[data-controller~=compose]').dataset.composeAutosaveDelayValue = '#{ms}'")
  end

  def wait_for_compose_editor
    wait_for_stimulus "compose"
    page.document.synchronize do
      raise Capybara::ExpectationNotMet, "The editor hasn't started" unless evaluate_script("document.querySelector('rhino-editor').hasInitialized")
    end
    page.evaluate_async_script("requestAnimationFrame(() => requestAnimationFrame(arguments[0]))")
  end

  def wait_for_quote_editable
    page.document.synchronize(10) do
      ready = evaluate_script("document.querySelector('.compose-quote iframe')?.contentDocument?.body?.isContentEditable === true")
      raise Capybara::ExpectationNotMet, "The quote frame is not editable yet" unless ready
    end
  end

  def take_out_of_quote(text)
    wait_for_quote_editable
    within_frame(find(".compose-quote iframe")) { find("p", text: text).click }
    page.execute_script(<<~JS, text)
      const quote = document.querySelector(".compose-quote iframe").contentDocument
      const paragraph = [...quote.querySelectorAll("p")].find(paragraph => paragraph.textContent.includes(arguments[0]))
      quote.getSelection().selectAllChildren(paragraph)
    JS
    page.driver.browser.action.send_keys(:backspace).perform
    within_frame(find(".compose-quote iframe")) { assert_no_text text }
  end
end
