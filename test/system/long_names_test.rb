# frozen_string_literal: true

require "application_system_test_case"

# A web address or a word without a space in it stays within what it is the name of
class LongNamesTest < ApplicationSystemTestCase
  LONG = "https://example.com/#{"apathwithoutanend" * 8}"

  setup { sign_in_as users(:one) }

  test "a card's title, on the board and in its sheet" do
    card = cards(:first_task)
    card.update!(title: LONG)
    visit tool_board_path(card.column.board.tool)
    assert_fits ".board-card-title", within: ".board-card"

    visit tool_board_path(card.column.board.tool, card: card.id)
    assert_fits "dialog[open] .card-sheet-title", within: "dialog[open]"
  end

  test "a todo's title, in the list and in its dialog" do
    item = todo_items(:pending_one)
    item.update!(title: LONG)
    visit tool_todo_path(tools(:my_todos))
    wait_for_turbo
    assert_fits "#todo-item-#{item.id} .todo-item-title", within: "main"

    find("#todo-item-#{item.id} [role=button][data-item-id]").click
    assert_fits "dialog[open] [data-todo-item-target='titleDisplay']", within: "dialog[open]"
  end

  test "a file in a chat, which keeps its size and its arrow in sight on a phone" do
    type = ToolType.find_or_create_by!(slug: "chat") { |t| t.assign_attributes(name: "Chat", icon: "message-circle", enabled: true) }
    tool = Tool.create!(name: "Team Chat", tool_type: type, owner: users(:one))
    message = tool.chat.messages.new(user: users(:one), body: "Here")
    message.files.attach(io: StringIO.new("%PDF"), filename: "#{"anamewithoutanend" * 6}.pdf", content_type: "application/pdf")
    message.save!
    page.current_window.resize_to(500, 900)
    visit tool_chat_path(tool)

    assert_fits ".chat-message a[download]", within: "main"
  ensure
    page.current_window.resize_to(1400, 1400)
  end

  private
    def assert_fits(selector, within:)
      element = find(selector, match: :first)
      over = page.evaluate_script(<<~JS, element, find(within, match: :first))
        ((name, around) => {
          const text = document.createRange()
          text.selectNodeContents(name)
          return Math.max(text.getBoundingClientRect().right, name.getBoundingClientRect().right) - around.getBoundingClientRect().right
        })(arguments[0], arguments[1])
      JS
      assert_operator over, :<=, 0, "#{selector} runs #{over}px out of #{within}"
    end
end
