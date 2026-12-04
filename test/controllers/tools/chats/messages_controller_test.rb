# frozen_string_literal: true

require "test_helper"

class Tools::Chats::MessagesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    chat_type = ToolType.find_or_create_by!(slug: "chat") { |type| type.name = "Chat"; type.icon = "message-circle"; type.enabled = true }
    @tool = Tool.create!(name: "Team Chat", tool_type: chat_type, owner: @user)
    @chat = @tool.chat
    sign_in_as @user
  end

  test "a failed send shows an error, and the next successful send clears it" do
    post tool_chat_messages_path(@tool), params: { message: { body: "" } }
    assert_response :unprocessable_entity
    assert_includes response.body, "can&#39;t be blank"

    post tool_chat_messages_path(@tool), params: { message: { body: "Hello" } }
    assert_response :success
    # A bare 200 with no body (the old behavior) would leave the previous
    # error showing forever — the response must carry a stream that actually
    # updates (clears) the error slot's contents. It must be "update", not
    # "replace": shared/error_flash renders no element with this id itself,
    # so a replace would remove the slot from the page entirely, leaving
    # nothing for a later failed send to target.
    assert_select "turbo-stream[action=update][target=?]", @tool.chat.part_id(:form_errors)
    assert_not_includes response.body, "can&#39;t be blank"
  end

  test "the error slot survives a clear so a later failed send can still show its error" do
    post tool_chat_messages_path(@tool), params: { message: { body: "" } }
    assert_response :unprocessable_entity

    post tool_chat_messages_path(@tool), params: { message: { body: "Hello" } }
    assert_response :success

    post tool_chat_messages_path(@tool), params: { message: { body: "" } }
    assert_response :unprocessable_entity
    assert_select "turbo-stream[action=update][target=?]", @tool.chat.part_id(:form_errors)
    assert_includes response.body, "can&#39;t be blank"
  end

  test "the chat page offers the older messages it didn't render" do
    messages = add_messages(Chats::Chat::MESSAGES_PER_PAGE + 5)

    get tool_chat_path(@tool)

    assert_response :success
    assert_select "##{@tool.chat.part_id(:older_messages)} a[href=?]", tool_chat_messages_path(@tool, before: messages[5].id)
    assert_no_match(/Message 0\b/, response.body)
    assert_match(/Message 5\b/, response.body)
  end

  test "a chat that fits on the page offers nothing older" do
    add_messages(3)

    get tool_chat_path(@tool)

    assert_response :success
    assert_select "##{@tool.chat.part_id(:older_messages)} a", false
  end

  test "older messages are prepended above the ones already on the page" do
    messages = add_messages(Chats::Chat::MESSAGES_PER_PAGE + 5)

    get tool_chat_messages_path(@tool, before: messages[5].id), headers: { "Accept" => "text/vnd.turbo-stream.html" }

    assert_response :success
    assert_select "turbo-stream[action=prepend][target=?]", @tool.chat.part_id(:messages) do
      assert_select "template", html: /Message 0\b/
      # The page already has this one; it comes back only to join its group
      assert_select "template", html: /Message 5\b/, count: 0
    end
    assert_select "turbo-stream[action=replace][target=?]", @tool.chat.part_id(:older_messages)
  end

  test "the day's separator moves up with the messages that now open it" do
    messages = add_messages(4)

    get tool_chat_messages_path(@tool, before: messages[2].id), headers: { "Accept" => "text/vnd.turbo-stream.html" }

    assert_response :success
    # Both pages hold messages from the same day, so the separator the page
    # already shows has to go — the prepended page brings its own, above the
    # older messages where it belongs.
    assert_select "turbo-stream[action=remove][target=?]", @tool.chat.part_id(:date, messages[1].created_at.to_date)
  end

  test "a group that straddles the page boundary stops repeating its author" do
    messages = add_messages(4)

    get tool_chat_messages_path(@tool, before: messages[2].id), headers: { "Accept" => "text/vnd.turbo-stream.html" }

    assert_response :success
    # Same person, same minute: the message the page opened with belongs to the
    # group the prepended page ends with, and is drawn again without the header
    assert_select "turbo-stream[action=replace][target=?]", "chats_message_#{messages[2].id}"
  end

  test "a message by someone else keeps its author across the page boundary" do
    other = users(:two)
    @tool.collaborators.create!(user: other, role: "collaborator")
    add_messages(2)
    boundary = @chat.messages.create!(user: other, body: "<p>Mine</p>")
    @chat.messages.create!(user: other, body: "<p>And another</p>")

    get tool_chat_messages_path(@tool, before: boundary.id), headers: { "Accept" => "text/vnd.turbo-stream.html" }

    assert_response :success
    assert_select "turbo-stream[action=replace][target=?]", "chats_message_#{boundary.id}", false
  end

  test "older messages render the New divider when first_unread_id falls in the page and carry it forward" do
    messages = add_messages(Chats::Chat::MESSAGES_PER_PAGE + 5)
    first_unread = messages[3]

    get tool_chat_messages_path(@tool, before: messages[5].id, first_unread_id: first_unread.id),
      headers: { "Accept" => "text/vnd.turbo-stream.html" }

    assert_response :success
    prepended = Nokogiri::HTML5.fragment(css_select("turbo-stream[action=prepend] template").first.inner_html)
    nodes = prepended.css(".chat-unread-divider, .chat-message[data-message-id]")
    order = nodes.map { |node| node["data-message-id"] ? node["data-message-id"].to_i : :divider }
    divider_index = order.index(:divider)
    assert_not_nil divider_index
    assert_equal [ messages[2].id, :divider, first_unread.id ], order[divider_index - 1, 3]

    # When there are older pages still, the trigger keeps carrying first_unread_id
    get tool_chat_messages_path(@tool, before: messages.last.id, first_unread_id: first_unread.id),
      headers: { "Accept" => "text/vnd.turbo-stream.html" }

    assert_response :success
    older_html = css_select("turbo-stream[action=replace][target='#{@tool.chat.part_id(:older_messages)}'] template").first.inner_html
    assert_includes older_html, "first_unread_id=#{first_unread.id}"
  end

  test "loading older messages does not fold the first unread boundary message into the preceding group" do
    messages = add_messages(4)
    boundary = messages[2]

    get tool_chat_messages_path(@tool, before: boundary.id, first_unread_id: boundary.id),
      headers: { "Accept" => "text/vnd.turbo-stream.html" }

    assert_response :success
    assert_select "turbo-stream[action=replace][target=?]", "chats_message_#{boundary.id}", false
  end

  test "the author is offered a form to edit their own message" do
    message = @chat.messages.create!(user: @user, body: "<p>Typo</p>")

    get edit_tool_chat_message_path(@tool, message)

    assert_response :success
    assert_select "turbo-frame#body_chats_message_#{message.id} form[action=?]", tool_chat_message_path(@tool, message)
  end

  test "someone else's message can't be edited from the page" do
    other = users(:two)
    @tool.collaborators.create!(user: other, role: "collaborator")
    message = @chat.messages.create!(user: other, body: "<p>Theirs</p>")

    get edit_tool_chat_message_path(@tool, message)

    assert_response :forbidden
  end

  test "an edit puts the rewritten message back on the page" do
    message = @chat.messages.create!(user: @user, body: "<p>Typo</p>")

    patch tool_chat_message_path(@tool, message), params: { message: { body: "<p>Fixed</p>" } }

    assert_response :success
    assert_select "turbo-stream[action=replace][target=?]", "chats_message_#{message.id}"
    assert_includes response.body, "Fixed"
    assert_predicate message.reload.edited_at, :present?
  end

  test "an edit in the middle of a run comes back without the author's name again" do
    add_messages(1)
    message = add_messages(1).first

    patch tool_chat_message_path(@tool, message), params: { message: { body: "<p>Fixed</p>" } }

    assert_response :success
    replaced = Nokogiri::HTML5.fragment(css_select("turbo-stream[action=replace] template").first.inner_html)
    # A continuation has no header; it shows its time, without AM or PM, on hover instead
    assert replaced.at_css("time[data-local-time-period-value='false']")
    assert_equal 1, replaced.css("time").size
  end

  test "an edited message says so" do
    @chat.messages.create!(user: @user, body: "<p>Rewritten</p>", edited_at: Time.current)

    get tool_chat_path(@tool)

    assert_response :success
    assert_select "[data-message-edited]", text: "edited"
  end

  test "a message that was never edited says nothing" do
    @chat.messages.create!(user: @user, body: "<p>As sent</p>")

    get tool_chat_path(@tool)

    assert_response :success
    assert_select "[data-message-edited]", false
  end

  private

  def add_messages(count)
    count.times.map { |index| @chat.messages.create!(user: @user, body: "<p>Message #{index}</p>") }
  end

  test "the chat page doesn't ask for the chat or a writer's picture once per message" do
    8.times { |i| @chat.messages.create!(user: i.even? ? @user : users(:two), body: "<p>Message #{i}</p>") }

    chats = avatars = 0
    counter = ->(*, payload) do
      chats += 1 if payload[:sql].include?('FROM "chats"')
      avatars += 1 if payload[:sql].include?("'avatar'")
    end
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") { get tool_chat_path(@tool) }

    assert_response :success
    assert_operator chats, :<=, 2, "the chat was asked for #{chats} times"
    assert_operator avatars, :<=, 6, "pictures were asked for #{avatars} times"
  end
end
