# frozen_string_literal: true

require "application_system_test_case"

class MailRecipientsTest < ApplicationSystemTestCase
  setup do
    @tool = tools(:my_mail)
    @account = @tool.mail_account
    sign_in_as(users(:one))
  end

  test "on a phone a long recipient list shows the first three recipients and expands in place" do
    message = create_message(
      to: [
        "Ann Lee <ann@example.com>",
        "Bob Chen <bob@example.com>",
        "Cara Diaz <cara@example.com>",
        "Dan Park <dan@example.com>"
      ],
      cc: [ "eve@example.com", "Fay Lin <fay@example.com>" ]
    )

    page.driver.browser.manage.window.resize_to(390, 844)
    visit tool_mail_path(@tool, message)
    wait_for_stimulus "mail-recipients"

    within "#mail-message-#{message.id} .mail-recipients" do
      assert_text "Ann Lee"
      assert_text "Bob Chen"
      assert_text "Cara Diaz"
      assert_no_text "Dan Park"
      assert_no_text "eve@example.com"
      assert_no_text "Fay Lin"
      assert_no_selector "dt", text: "Cc"
      assert_selector "button.mail-recipients-more[aria-expanded='false']", text: "+3 more"

      click_button "+3 more"

      assert_no_selector "button.mail-recipients-more"
      assert_text "Dan Park"
      assert_text "eve@example.com"
      assert_text "Fay Lin"
      assert_selector "dt", text: "Cc"
    end
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  test "on a phone a list spanning To and Cc counts three recipients across headers" do
    message = create_message(
      to: [ "Ann Lee <ann@example.com>", "Bob Chen <bob@example.com>" ],
      cc: [ "Cara Diaz <cara@example.com>", "Dan Park <dan@example.com>", "eve@example.com" ]
    )

    page.driver.browser.manage.window.resize_to(390, 844)
    visit tool_mail_path(@tool, message)
    wait_for_stimulus "mail-recipients"

    within "#mail-message-#{message.id} .mail-recipients" do
      assert_selector "dt", text: "To"
      assert_selector "dt", text: "Cc"
      assert_text "Ann Lee"
      assert_text "Bob Chen"
      assert_text "Cara Diaz"
      assert_no_text "Dan Park"
      assert_no_text "eve@example.com"
      assert_button "+2 more"

      click_button "+2 more"

      assert_no_selector "button.mail-recipients-more"
      assert_text "Dan Park"
      assert_text "eve@example.com"
    end
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  test "on a phone three or fewer recipients show without a more button" do
    message = create_message(
      to: [ "Ann Lee <ann@example.com>", "Bob Chen <bob@example.com>" ],
      cc: [ "cara@example.com" ]
    )

    page.driver.browser.manage.window.resize_to(390, 844)
    visit tool_mail_path(@tool, message)

    within "#mail-message-#{message.id} .mail-recipients" do
      assert_text "Ann Lee"
      assert_text "Bob Chen"
      assert_text "cara@example.com"
      assert_no_selector "button.mail-recipients-more", visible: :all
    end
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  test "on a wide screen a long recipient list shows everyone without a more button" do
    message = create_message(
      to: [
        "Ann Lee <ann@example.com>",
        "Bob Chen <bob@example.com>",
        "Cara Diaz <cara@example.com>",
        "Dan Park <dan@example.com>"
      ],
      cc: [ "eve@example.com" ]
    )

    visit tool_mail_path(@tool, message)

    within "#mail-message-#{message.id} .mail-recipients" do
      assert_text "Ann Lee"
      assert_text "Bob Chen"
      assert_text "Cara Diaz"
      assert_text "Dan Park"
      assert_text "eve@example.com"
      assert_no_selector "button.mail-recipients-more"
    end
  end

  test "clicking a recipient starts a new mail to them" do
    message = create_message(
      to: [ "Ann Lee <ann@example.com>" ],
      cc: [ "joe@example.com" ]
    )

    visit tool_mail_path(@tool, message)
    wait_for_stimulus "mail-recipients"

    find("#mail-message-#{message.id} .mail-recipients a", text: "Ann Lee").click
    assert_selector "form[data-controller~='compose']"
    assert_selector "[data-recipients-field-value='to'] [data-recipients-target='token'][data-address='ann@example.com'][data-name='Ann Lee']"

    visit tool_mail_path(@tool, message)
    wait_for_stimulus "mail-recipients"

    find("#mail-message-#{message.id} .mail-recipient", text: "joe@example.com").find("a").click
    assert_selector "form[data-controller~='compose']"
    assert_selector "[data-recipients-field-value='to'] [data-recipients-target='token'][data-address='joe@example.com']"
  end

  test "dragging across a recipient selects the address without leaving the message" do
    message = create_message(
      to: [ "Ann Lee <ann@example.com>" ],
      cc: [ "joe@example.com" ]
    )

    visit tool_mail_path(@tool, message)
    wait_for_stimulus "mail-recipients"

    assert_no_selector "#mail-message-#{message.id} .mail-recipients a", text: "ann@example.com"
    assert_no_selector "#mail-message-#{message.id} .mail-recipients a", text: "joe@example.com"

    address = find("#mail-message-#{message.id} .mail-recipient-address", text: "ann@example.com")
    rect = address.evaluate_script("(({ left, right, top, height }) => ({ left, right, top, height }))(this.getBoundingClientRect())")
    y = (rect["top"] + rect["height"] / 2.0).round
    page.driver.browser.action
      .move_to_location(rect["left"].floor, y)
      .click_and_hold
      .move_to_location(rect["right"].ceil, y)
      .release
      .perform

    selected = page.evaluate_script("window.getSelection().toString()")
    assert_includes selected, "ann@example."
    assert_no_selector "form[data-controller~='compose']"
    assert_selector ".mail-detail-header h1", text: message.subject

    alone = find("#mail-message-#{message.id} .mail-recipient-alone", text: "joe@example.com")
    alone_rect = alone.evaluate_script("(({ left, right, top, height }) => ({ left, right, top, height }))(this.getBoundingClientRect())")
    alone_y = (alone_rect["top"] + alone_rect["height"] / 2.0).round
    page.driver.browser.action
      .move_to_location(alone_rect["left"].floor, alone_y)
      .click_and_hold
      .move_to_location(alone_rect["right"].floor, alone_y)
      .release
      .perform

    selected_alone = page.evaluate_script("window.getSelection().toString()")
    assert_includes selected_alone, "joe@example."
    assert_no_selector "form[data-controller~='compose']"
    assert_selector ".mail-detail-header h1", text: message.subject
  end

  test "the message toggle button sets and toggles aria-expanded" do
    first = create_message(
      to: [ "ann@example.com" ],
      subject: "Quarterly review",
      thread_id: "thread-aria-expanded",
      sent_at: 2.hours.ago
    )
    second = create_message(
      to: [ "ann@example.com" ],
      subject: "Re: Quarterly review",
      thread_id: "thread-aria-expanded",
      sent_at: 1.hour.ago
    )

    visit tool_mail_path(@tool, second)
    wait_for_stimulus "collapse", "#mail-message-#{first.id}"
    wait_for_stimulus "collapse", "#mail-message-#{second.id}"

    assert_selector "#mail-message-#{first.id} .mail-message-toggle[aria-expanded='false']"
    assert_selector "#mail-message-#{second.id} .mail-message-toggle[aria-expanded='true']"

    find("#mail-message-#{first.id} .mail-message-toggle").click
    assert_selector "#mail-message-#{first.id} .mail-message-toggle[aria-expanded='true']"

    find("#mail-message-#{first.id} .mail-message-toggle").click
    assert_selector "#mail-message-#{first.id} .mail-message-toggle[aria-expanded='false']"

    find("#mail-message-#{second.id} .mail-message-toggle").click
    assert_selector "#mail-message-#{second.id} .mail-message-toggle[aria-expanded='false']"

    find("#mail-message-#{second.id} .mail-message-face").click
    assert_selector "#mail-message-#{second.id} .mail-message-toggle[aria-expanded='true']"
  end

  private

  def create_message(to:, cc: [], subject: "Team update", thread_id: "thread-#{SecureRandom.hex(4)}", sent_at: 1.hour.ago)
    @account.messages.create!(
      message_id: "<#{SecureRandom.uuid}@example.com>",
      folder: "INBOX",
      subject: subject,
      from_address: "sender@example.com",
      from_name: "Friendly Sender",
      to_addresses: to.to_json,
      cc_addresses: cc.any? ? cc.to_json : nil,
      body_plain: "Hello everyone.",
      read: true,
      sent_at: sent_at,
      thread_id: thread_id
    )
  end
end
