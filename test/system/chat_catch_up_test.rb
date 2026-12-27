# frozen_string_literal: true

require "application_system_test_case"

# A chat whose line was down for a while (a laptop that slept) shows what it missed
class ChatCatchUpTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @colleague = users(:two)
    @tool = make_chat("Team Chat")
    @chat = @tool.chat
    sign_in_as @user
  end

  test "what was said, changed and removed while the line was down is there when it is back" do
    say "Yesterday's", created_at: 1.day.ago
    edited = say "Tpyo"
    removed = say "Never mind"
    liked = say "Lunch?"
    open_chat

    cut_the_line
    edited.update!(body: "<p>Typo</p>", edited_at: Time.current)
    removed.destroy!
    liked.reactions.create!(user: @colleague, emoji: "🎉")
    first = say "First missed"
    second = say "Second missed"
    assert_no_text "First missed", wait: 1
    restore_the_line

    assert_text "Second missed"
    assert_equal shown_after_loading_again { [ edited, liked, first, second ].map(&:id) }, parts_shown
    assert_no_text "Tpyo"
    assert_no_text "Never mind"
    assert_selector "##{dom_id(liked)} .chat-reaction", text: "🎉"
    assert_at_newest_message

    # And the line works: what is said now arrives, once
    say "Live again"
    assert_selector ".chat-messages [data-message-id]", text: "Live again", count: 1
  end

  test "a first missed message in an empty chat takes the place of the empty state" do
    open_chat
    assert_text "No messages yet"

    cut_the_line
    say "Anyone?"
    restore_the_line

    assert_text "Anyone?"
    assert_no_text "No messages yet"
  end

  test "what is being typed, the older messages and the place of a reader who scrolled up stay" do
    messages = (Chats::Chat::MESSAGES_PER_PAGE + 10).times.map { |index| say "Message #{index}." }
    open_chat
    scroll_chat_to 0
    assert_text "Message 0."
    editable = find("form rhino-editor .ProseMirror")
    editable.click
    editable.send_keys("Half a sentence")
    scroll_chat_to 600
    reading = messages.find { |message| top_of(message) > 100 }
    top = top_of(reading)

    cut_the_line
    messages.first.destroy!
    say "Missed one"
    say "Missed two"
    restore_the_line

    assert_selector ".chat-new-messages-pill", text: "2 new messages"
    assert_no_text "Message 0."
    assert_text "Message 1."
    assert_in_delta top, top_of(reading), 2
    assert_selector "form rhino-editor .ProseMirror", text: "Half a sentence"

    find(".chat-new-messages-pill").click
    assert_at_newest_message
    assert_text "Missed two"
  end

  test "a message being rewritten keeps its form" do
    mine = @chat.messages.create!(user: @user, body: "<p>See you at 3</p>")
    open_chat
    find("##{dom_id(mine)} [data-message-edit] a", visible: :all).execute_script("this.click()")
    editable = find("##{dom_id(mine)} rhino-editor .ProseMirror")
    editable.click
    editable.send_keys([ :end ], " sharp")

    cut_the_line
    say "Missed"
    restore_the_line

    assert_text "Missed"
    assert_selector "##{dom_id(mine)} rhino-editor .ProseMirror", text: "See you at 3 sharp"
  end

  test "the first connection asks for nothing" do
    say "Here"
    open_chat
    sleep 1

    assert_equal 0, times_asked
  end

  test "two chats in the workspace each get their own" do
    other = make_chat("Side Chat")
    say "Team before"
    say "Side before", chat: other.chat
    page.driver.browser.manage.delete_cookie("workspace")
    visit workspace_path(open: tool_path(@tool))
    wait_for_stimulus "workspace"
    page.execute_script("window.dispatchEvent(new CustomEvent('workspace:open', { detail: { url: arguments[0] } }))", tool_path(other))
    assert_selector "turbo-cable-stream-source[data-chat-target][connected]", count: 2, visible: :all

    cut_the_line
    say "For the team"
    say "For the side", chat: other.chat
    restore_the_line

    team, side = [ @chat, other.chat ].map { |chat| "##{chat.part_id(:messages)}" }
    assert_selector "#{team} [data-message-id]", text: "For the team", count: 1
    assert_selector "#{side} [data-message-id]", text: "For the side", count: 1
    assert_no_selector team, text: "For the side"
    assert_no_selector side, text: "For the team"
    assert_current_path workspace_path
  end

  private

  def make_chat(name)
    type = ToolType.find_or_create_by!(slug: "chat") { |t| t.assign_attributes(name: "Chat", icon: "message-circle", enabled: true) }
    Tool.create!(name: name, tool_type: type, owner: @user).tap { |tool| tool.collaborators.create!(user: @colleague, role: "collaborator") }
  end

  def say(text, chat: @chat, **attributes)
    chat.messages.create!(user: @colleague, body: "<p>#{text}</p>", **attributes)
  end

  def dom_id(record) = ActionView::RecordIdentifier.dom_id(record)

  def open_chat
    visit tool_chat_path(@tool)
    wait_for_turbo
    wait_for_stimulus "chat"
    assert_selector "turbo-cable-stream-source[data-chat-target][connected]", visible: :all
  end

  # Turbo's own Action Cable connection, which messages come over, closed and kept from
  # coming back by itself: a laptop asleep
  def cut_the_line
    with_the_line("consumer.connection.open = () => false; consumer.connection.close({ allowReconnect: false })")
    assert_no_selector "turbo-cable-stream-source[data-chat-target][connected]", visible: :all
  end

  def restore_the_line
    with_the_line("delete consumer.connection.open; consumer.connection.open()")
    assert_selector "turbo-cable-stream-source[data-chat-target][connected]", visible: :all
  end

  def with_the_line(script)
    page.evaluate_async_script(<<~JS)
      const done = arguments[arguments.length - 1]
      import("@hotwired/turbo-rails").then(({ cable }) => cable.getConsumer()).then((consumer) => { #{script}; done() })
    JS
  end

  def times_asked
    page.evaluate_script("performance.getEntriesByType('resource').filter((entry) => new URL(entry.name).searchParams.has('from')).length")
  end

  # The days and messages of the list in order, each message with whether it opens a group
  def parts_shown
    page.evaluate_script(<<~JS)
      Array.from(document.querySelector(".chat-messages").children).filter((part) => part.id)
        .map((part) => `${part.id} ${part.dataset.messageVersion ?? part.textContent.trim()}`)
    JS
  end

  # What the page draws when it is loaded, in a tab of its own; checks that the messages
  # asked about are in it
  def shown_after_loading_again
    window = open_new_window
    within_window(window) do
      visit tool_chat_path(@tool)
      wait_for_stimulus "chat"
      parts_shown.tap do |parts|
        yield.each { |id| assert parts.any? { |part| part.start_with?("chats_message_#{id} ") } }
      end
    end
  ensure
    window&.close
  end

  def scroll_chat_to(top)
    execute_script("document.querySelector(\"[data-chat-target='messages']\").scrollTop = #{top}")
  end

  def top_of(message)
    evaluate_script("document.getElementById('#{dom_id(message)}').getBoundingClientRect().top - document.querySelector(\"[data-chat-target='messages']\").getBoundingClientRect().top")
  end

  def assert_at_newest_message
    page.document.synchronize do
      left = evaluate_script("(() => { const list = document.querySelector(\"[data-chat-target='messages']\"); return list.scrollHeight - list.scrollTop - list.clientHeight })()")
      raise Capybara::ExpectationNotMet, "the chat isn't at its newest message" unless left < 5
    end
  end
end
