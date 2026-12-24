# frozen_string_literal: true

require "test_helper"

class CollaboratorTest < ActiveSupport::TestCase
  include ActionCable::TestHelper

  setup do
    @collaborator = collaborators(:two_shared_board)
  end

  test "muted? returns false when muted_at is nil" do
    refute @collaborator.muted?
  end

  test "mute! sets muted_at to the current time" do
    travel_to Time.zone.local(2026, 5, 29, 9, 0) do
      @collaborator.mute!

      assert @collaborator.reload.muted?
      assert_equal Time.zone.local(2026, 5, 29, 9, 0), @collaborator.muted_at
    end
  end

  test "unmute! clears muted_at" do
    @collaborator.mute!

    @collaborator.unmute!

    assert_nil @collaborator.reload.muted_at
    refute @collaborator.muted?
  end

  test "muted scope returns only muted collaborators" do
    @collaborator.mute!

    assert_includes Collaborator.muted, @collaborator
    refute_includes Collaborator.unmuted, @collaborator
  end

  test "unmuted scope returns only collaborators without muted_at" do
    assert_includes Collaborator.unmuted, @collaborator

    @collaborator.mute!

    refute_includes Collaborator.unmuted, @collaborator
  end

  test "destroying a collaborator deletes their notifications about the tool" do
    removed = @collaborator.user
    about_tool = ChatMessageNotifier.with(message: "hi", sender: users(:one), tool: @collaborator.tool).deliver(removed)
    elsewhere = ChatMessageNotifier.with(message: "hi", sender: users(:one), tool: tools(:other_calendar)).deliver(removed)

    @collaborator.destroy

    assert_equal [ elsewhere ], removed.notifications.map(&:event)
    assert Noticed::Event.exists?(about_tool.id)
  end

  test "destroying a collaborator keeps other people's notifications about the tool" do
    event = ChatMessageNotifier.with(message: "hi", sender: @collaborator.user, tool: @collaborator.tool).deliver([ users(:one), @collaborator.user ])

    @collaborator.destroy

    assert_equal [ event ], users(:one).notifications.map(&:event)
  end

  test "destroying a collaborator hands back the todos they were assigned on that tool" do
    tool = tools(:my_todos)
    membership = tool.collaborators.create!(user: users(:two), role: "collaborator")
    mine = todo_items(:pending_one)
    mine.update!(assigned_user: users(:two))
    elsewhere = todo_items(:other_item)
    elsewhere.update!(assigned_user: users(:two))

    membership.destroy

    assert_nil mine.reload.assigned_user
    assert_equal users(:two), elsewhere.reload.assigned_user
  end

  test "destroying a collaborator hands back the cards they were assigned on that tool" do
    column = boards(:shared).columns.create!(name: "To Do", position: 0)
    card = column.cards.create!(title: "Shared card", position: 0)
    card.update!(assigned_user: users(:two))

    @collaborator.destroy

    assert_nil card.reload.assigned_user
  end

  test "demoting the tool creator hands tool owner_id to another owner" do
    tool = tools(:shared_board)
    @collaborator.update!(role: "owner")

    collaborators(:one_shared_board).update!(role: "collaborator")

    assert_equal users(:two), tool.reload.owner
  end

  # A channel asks about access when it is subscribed to; a page left open would
  # keep hearing the tool. Their pages reconnect, and every channel asks again.
  test "someone who leaves or is removed has their pages reconnect" do
    pages = ActionCable.server.remote_connections.where(current_user: @collaborator.user, access_token: nil).send(:internal_channel)

    assert_broadcast_on(pages, { type: "disconnect", reconnect: true }) do
      @collaborator.destroy!
    end
  end

  test "a tool that goes takes its people along without reconnecting anyone" do
    pages = ActionCable.server.remote_connections.where(current_user: @collaborator.user, access_token: nil).send(:internal_channel)

    assert_no_broadcasts(pages) do
      @collaborator.tool.destroy!
    end
  end

  test "someone whose account goes has their pages reconnect, and are let in nowhere" do
    user = @collaborator.user
    pages = ActionCable.server.remote_connections.where(current_user: user, access_token: nil).send(:internal_channel)

    user.destroy!

    assert_not_empty broadcasts(pages)
    assert broadcasts(pages).all? { |message| ActiveSupport::JSON.decode(message) == { "type" => "disconnect", "reconnect" => true } }
  end
end
