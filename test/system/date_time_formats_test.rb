# frozen_string_literal: true

require "application_system_test_case"

class DateTimeFormatsTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @user.update!(timezone: "UTC", locale: "en")
    @evening = Time.now.utc.change(hour: 19, min: 46)

    @mail_tool = tools(:my_mail)
    mails_messages(:inbox_unread).update_columns(sent_at: @evening)

    chat_type = ToolType.find_or_create_by!(slug: "chat") { |t| t.name = "Chat"; t.icon = "message-circle"; t.enabled = true }
    @chat_tool = Tool.create!(name: "Team Chat", tool_type: chat_type, owner: @user)
    @chat_tool.chat.messages.create!(user: @user, body: "Evening news", created_at: @evening)
  end

  test "on the 24-hour clock the mail list and the chat say 19:46" do
    @user.update!(clock: "24")
    sign_in_as(@user)

    visit tool_mails_path(@mail_tool)
    assert_text "Welcome to Dobase"
    assert_text "19:46"
    assert_no_text "7:46 PM"

    visit tool_chat_path(@chat_tool)
    wait_for_stimulus "local-time"
    assert_selector ".chat-messages time", text: "19:46"
    assert_no_selector ".chat-messages time", text: "PM"
  end

  test "on the 12-hour clock they say 7:46 PM" do
    @user.update!(clock: "12")
    sign_in_as(@user)

    visit tool_mails_path(@mail_tool)
    assert_text "Welcome to Dobase"
    assert_text "7:46 PM"
    assert_no_text "19:46"

    visit tool_chat_path(@chat_tool)
    wait_for_stimulus "local-time"
    assert_selector ".chat-messages time", text: "7:46 PM"
  end

  test "the clock is chosen beside the language, and the page takes it at once" do
    sign_in_as(@user)
    visit edit_profile_path

    select "24-hour (19:46)", from: "Clock"
    click_on "Save changes"

    assert_text "Profile updated."
    assert_equal "24", @user.reload.clock
    assert_equal "24", JSON.parse(page.evaluate_script("document.querySelector('meta[name=\"date-time-format\"]').content"))["clock"]
  end
end
