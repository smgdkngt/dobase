# frozen_string_literal: true

require "test_helper"

module Rooms
  class RoomTest < ActiveSupport::TestCase
    test "belongs to a tool" do
      room = rooms(:team_standup)
      assert_equal tools(:my_room), room.tool
    end

    test "livekit_room_name is deterministic" do
      room = rooms(:team_standup)
      assert_equal "room-#{room.tool_id}", room.livekit_room_name
    end

    test "livekit_room_name starts with LIVEKIT_ROOM_PREFIX, so apps can share a LiveKit server" do
      room = rooms(:team_standup)
      previous, ENV["LIVEKIT_ROOM_PREFIX"] = ENV["LIVEKIT_ROOM_PREFIX"], "demo-"

      assert_equal "demo-room-#{room.tool_id}", room.livekit_room_name
    ensure
      ENV["LIVEKIT_ROOM_PREFIX"] = previous
    end

    test "validates uniqueness of tool" do
      room = rooms(:team_standup)
      duplicate = Rooms::Room.new(tool: room.tool)
      assert_not duplicate.valid?
    end

    test "auto-creates room when room tool is created" do
      tool = Tool.create!(name: "New Room", tool_type: tool_types(:room), owner: users(:one))
      assert_not_nil tool.room
      assert_equal "room-#{tool.id}", tool.room.livekit_room_name
    end

    test "record_participant! tracks active users per nonce and deduplicates multiple devices" do
      room = rooms(:team_standup)
      now = Time.current

      assert room.record_participant!(users(:one), nonce: "one-laptop", at: now)
      assert room.record_participant!(users(:two), nonce: "two-laptop", at: now + 5.seconds)
      assert_not room.record_participant!(users(:one), nonce: "one-phone", at: now + 10.seconds)

      assert_equal 3, room.participants.count
      assert_equal [ users(:one), users(:two) ], room.active_users(at: now + 30.seconds)
      assert room.active_call?(at: now + 30.seconds)
    end

    test "touch_participant! refreshes only the matching nonce and ignores removed nonces" do
      room = rooms(:team_standup)
      now = Time.current

      room.record_participant!(users(:one), nonce: "call-a", at: now)
      assert room.touch_participant!(users(:one), nonce: "call-a", at: now + 30.seconds)
      assert_in_delta (now + 30.seconds).to_f, room.participants.find_by!(nonce: "call-a").last_seen_at.to_f, 1.0

      assert_not room.touch_participant!(users(:one), nonce: "gone-nonce", at: now + 40.seconds)
      assert_equal 1, room.participants.count
    end

    test "stale participants drop out after 120 seconds and are pruned when checked" do
      room = rooms(:team_standup)
      started = Time.current

      room.record_participant!(users(:one), nonce: "one-a", at: started)
      assert room.active_call?(at: started + 119.seconds)
      assert_not room.active_call?(at: started + 121.seconds)
      assert_empty room.active_users(at: started + 121.seconds)

      assert room.record_participant!(users(:two), nonce: "two-a", at: started + 125.seconds)
      assert_equal [ users(:two) ], room.participants.reload.map(&:user)
    end

    test "remove_participant! deletes only the matching device nonce" do
      room = rooms(:team_standup)
      room.record_participant!(users(:one), nonce: "laptop")
      room.record_participant!(users(:one), nonce: "phone")
      room.record_participant!(users(:two), nonce: "desk")

      assert_not room.remove_participant!(users(:one), nonce: "laptop")
      assert_equal [ users(:one), users(:two) ], room.active_users

      assert room.remove_participant!(users(:one), nonce: "phone")
      assert_equal [ users(:two) ], room.active_users
    end

    test "room_participants foreign keys cascade on delete" do
      tool = Tool.create!(name: "Temp Room", tool_type: tool_types(:room), owner: users(:one))
      user = User.create!(first_name: "Temp", last_name: "User", email_address: "temp-fk@example.com", password: "password123")
      tool.room.record_participant!(user, nonce: "dev-1")
      tool.room.record_participant!(users(:one), nonce: "dev-2")

      User.where(id: user.id).delete_all
      assert_equal [ users(:one).id ], tool.room.participants.reload.pluck(:user_id)

      Rooms::Room.where(id: tool.room.id).delete_all
      assert_empty Rooms::Participant.where(room_id: tool.room.id)
    end

    test "Tool.in_call_tool_ids_for excludes the current user and respects mute and 120s staleness" do
      room = rooms(:team_standup)
      tool = room.tool
      tool.collaborators.create!(user: users(:two), role: "collaborator")
      now = Time.current

      assert_empty Tool.in_call_tool_ids_for(users(:one), at: now)
      assert_empty Tool.in_call_tool_ids_for(users(:two), at: now)

      room.record_participant!(users(:one), nonce: "one-call", at: now)
      assert_empty Tool.in_call_tool_ids_for(users(:one), at: now)
      assert_equal Set[tool.id], Tool.in_call_tool_ids_for(users(:two), at: now)
      assert_equal Set[tool.id], Tool.in_call_tool_ids_for(users(:two), at: now + 119.seconds)
      assert_empty Tool.in_call_tool_ids_for(users(:two), at: now + 121.seconds)

      room.record_participant!(users(:two), nonce: "two-call", at: now)
      assert_equal Set[tool.id], Tool.in_call_tool_ids_for(users(:one), at: now)

      tool.collaborators.find_by!(user: users(:two)).update!(muted_at: now)
      assert_empty Tool.in_call_tool_ids_for(users(:two), at: now)
    end
  end
end
