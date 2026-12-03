# frozen_string_literal: true

require "test_helper"

class ToolTest < ActiveSupport::TestCase
  include ActionCable::TestHelper

  test "deletion_confirmation includes name, content counts, and shared count" do
    board = tools(:shared_board)
    column = boards(:shared).columns.create!(name: "To Do", position: 0)
    3.times { |i| column.cards.create!(title: "Card #{i}", position: i) }

    assert_equal "Delete Shared Board (3 cards, shared with 1 person)? You can restore it from Trash within 30 days.",
      board.deletion_confirmation(by: users(:one))
  end

  test "deletion_confirmation omits content when empty and sharing when solo" do
    assert_equal "Delete Team Standup? You can restore it from Trash within 30 days.",
      tools(:my_room).deletion_confirmation(by: users(:one))
  end

  test "deletion_confirmation counts files and folders" do
    assert_equal "Delete My Files (3 files, 3 folders)? You can restore it from Trash within 30 days.",
      tools(:my_files).deletion_confirmation(by: users(:one))
  end

  test "deletion_confirmation counts todos, docs, events, and emails" do
    assert_match(/\ADelete My Todos \(\d+ todos?\)\? You can restore it from Trash within 30 days\.\z/,
      tools(:my_todos).deletion_confirmation(by: users(:one)))
    assert_match(/\ADelete My Documents \(\d+ documents?\)\? You can restore it from Trash within 30 days\.\z/,
      tools(:my_docs).deletion_confirmation(by: users(:one)))
    assert_match(/\ADelete My Calendar \(\d+ events?\)\? You can restore it from Trash within 30 days\.\z/,
      tools(:my_calendar).deletion_confirmation(by: users(:one)))
    assert_match(/\ADelete My Mail \(\d+ emails?\)\? You can restore it from Trash within 30 days\.\z/,
      tools(:my_mail).deletion_confirmation(by: users(:one)))
  end

  test "notify_deleted delivers ToolDeletedNotifier and broadcasts tool_deleted in recipient locale" do
    recipient = users(:two)
    recipient.update!(locale: "nl")

    assert_broadcast_on("notifications:#{recipient.id}", type: "tool_deleted", tool_id: 99, tool_name: "Roadmap", message: "User One heeft Roadmap verwijderd") do
      Tool.notify_deleted(tool_id: 99, tool_name: "Roadmap", recipients: [ recipient ], deleted_by: users(:one))
    end

    notification = recipient.notifications.joins(:event).find_by(noticed_events: { type: "ToolDeletedNotifier" })
    assert notification
    assert_equal "User One deleted Roadmap", notification.message
  end
end
