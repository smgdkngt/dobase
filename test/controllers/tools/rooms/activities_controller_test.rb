# frozen_string_literal: true

require "test_helper"

module Tools
  module Rooms
    class ActivitiesControllerTest < ActionDispatch::IntegrationTest
      include ActionCable::TestHelper

      setup do
        @user = users(:one)
        @other_user = users(:two)
        sign_in_as @user
        @tool = tools(:my_room)
        @tool.collaborators.create!(user: @other_user, role: "collaborator")
      end

      test "create records participant and broadcasts active room_activity and presence participants" do
        assert_broadcast_on("notifications:#{@other_user.id}", type: "room_activity", tool_id: @tool.id, active: true) do
          assert_broadcasts(PresenceChannel.broadcasting_for(@tool), 1) do
            assert_no_broadcasts("notifications:#{@user.id}") do
              post tool_room_activity_path(@tool), params: { nonce: "call-1" }, as: :json
            end
          end
        end
        assert_response :no_content
        assert_equal [ @user ], @tool.room.active_users
      end

      test "create without a nonce is rejected" do
        post tool_room_activity_path(@tool), as: :json
        assert_response :unprocessable_entity
      end

      test "create for a second device of the same user adds a row without re-broadcasting" do
        post tool_room_activity_path(@tool), params: { nonce: "laptop" }, as: :json
        assert_response :no_content

        assert_no_broadcasts("notifications:#{@other_user.id}") do
          assert_no_broadcasts(PresenceChannel.broadcasting_for(@tool)) do
            post tool_room_activity_path(@tool), params: { nonce: "phone" }, as: :json
          end
        end
        assert_response :no_content
        assert_equal 2, @tool.room.participants.count
        assert_equal [ @user ], @tool.room.active_users
      end

      test "update touches last_seen_at without broadcasting within 60 seconds and refreshes once per minute" do
        travel_to Time.current do
          post tool_room_activity_path(@tool), params: { nonce: "call-1" }, as: :json
          first_seen = @tool.room.participants.find_by!(user: @user, nonce: "call-1").last_seen_at

          travel 30.seconds
          writes = []
          subscriber = ActiveSupport::Notifications.subscribe("sql.active_record") do |_name, _start, _finish, _id, payload|
            sql = payload[:sql].to_s
            writes << sql if sql.match?(/\A\s*(INSERT|UPDATE|DELETE)\b/i)
          end
          begin
            assert_no_broadcasts("notifications:#{@other_user.id}") do
              assert_no_broadcasts(PresenceChannel.broadcasting_for(@tool)) do
                patch tool_room_activity_path(@tool), params: { nonce: "call-1" }, as: :json
              end
            end
          ensure
            ActiveSupport::Notifications.unsubscribe(subscriber)
          end
          assert_response :no_content
          assert_equal 1, writes.count { |sql| sql.include?("room_participants") }
          assert writes.none? { |sql| sql.match?(/\A\s*(INSERT|DELETE)\b/i) && sql.include?("room_participants") }
          refreshed_seen = @tool.room.participants.find_by!(user: @user, nonce: "call-1").last_seen_at
          assert_operator refreshed_seen, :>, first_seen
          assert_equal 1, @tool.room.participants.count

          travel 30.seconds
          assert_broadcast_on("notifications:#{@other_user.id}", type: "room_activity", tool_id: @tool.id, active: true) do
            assert_broadcasts(PresenceChannel.broadcasting_for(@tool), 1) do
              assert_no_broadcasts("notifications:#{@user.id}") do
                patch tool_room_activity_path(@tool), params: { nonce: "call-1" }, as: :json
              end
            end
          end
          assert_response :no_content

          travel 30.seconds
          assert_no_broadcasts("notifications:#{@other_user.id}") do
            assert_no_broadcasts(PresenceChannel.broadcasting_for(@tool)) do
              patch tool_room_activity_path(@tool), params: { nonce: "call-1" }, as: :json
            end
          end
        end
      end

      test "update broadcasts immediately when pruning a stale participant changes the roster" do
        travel_to Time.current do
          @tool.room.record_participant!(@other_user, nonce: "other-1", at: Time.current)
          post tool_room_activity_path(@tool), params: { nonce: "call-1" }, as: :json

          travel 90.seconds
          patch tool_room_activity_path(@tool), params: { nonce: "call-1" }, as: :json
          assert_equal 2, @tool.room.active_users.size

          travel 35.seconds
          assert_broadcast_on("notifications:#{@other_user.id}", type: "room_activity", tool_id: @tool.id, active: true) do
            assert_broadcasts(PresenceChannel.broadcasting_for(@tool), 1) do
              patch tool_room_activity_path(@tool), params: { nonce: "call-1" }, as: :json
            end
          end
          assert_response :no_content
          assert_equal [ @user ], @tool.room.active_users
        end
      end

      test "late update for a nonce whose row was already removed is ignored" do
        post tool_room_activity_path(@tool), params: { nonce: "call-1" }, as: :json
        delete tool_room_activity_path(@tool), params: { nonce: "call-1" }, as: :json
        assert_empty @tool.room.active_users

        assert_no_broadcasts("notifications:#{@other_user.id}") do
          assert_no_broadcasts(PresenceChannel.broadcasting_for(@tool)) do
            patch tool_room_activity_path(@tool), params: { nonce: "call-1" }, as: :json
          end
        end
        assert_response :no_content
        assert_empty @tool.room.participants.reload
      end

      test "destroy removes participant and broadcasts an inactive room_activity ping when the call is empty" do
        @tool.room.record_participant!(@user, nonce: "call-1")

        assert_broadcast_on("notifications:#{@other_user.id}", type: "room_activity", tool_id: @tool.id, active: false) do
          assert_broadcasts(PresenceChannel.broadcasting_for(@tool), 1) do
            delete tool_room_activity_path(@tool), params: { nonce: "call-1" }, as: :json
          end
        end
        assert_response :no_content
        assert_empty @tool.room.active_users
      end

      test "destroy removes only the leaving device and does not flicker while another device stays" do
        @tool.room.record_participant!(@user, nonce: "laptop")
        @tool.room.record_participant!(@user, nonce: "phone")

        assert_no_broadcasts("notifications:#{@other_user.id}") do
          assert_no_broadcasts(PresenceChannel.broadcasting_for(@tool)) do
            delete tool_room_activity_path(@tool), params: { nonce: "laptop" }, as: :json
          end
        end
        assert_response :no_content
        assert_equal [ @user ], @tool.room.active_users

        assert_broadcast_on("notifications:#{@other_user.id}", type: "room_activity", tool_id: @tool.id, active: false) do
          assert_broadcasts(PresenceChannel.broadcasting_for(@tool), 1) do
            delete tool_room_activity_path(@tool), params: { nonce: "phone" }, as: :json
          end
        end
        assert_response :no_content
        assert_empty @tool.room.active_users
      end

      test "destroy keeps the indicator active for bystanders while another participant remains" do
        third_user = User.create!(first_name: "Priya", last_name: "Nair", email_address: "priya-room@example.com", password: "password123")
        @tool.collaborators.create!(user: third_user, role: "collaborator")
        @tool.room.record_participant!(@user, nonce: "u1")
        @tool.room.record_participant!(@other_user, nonce: "u2")

        assert_broadcast_on("notifications:#{third_user.id}", type: "room_activity", tool_id: @tool.id, active: true) do
          assert_broadcast_on("notifications:#{@other_user.id}", type: "room_activity", tool_id: @tool.id, active: false) do
            delete tool_room_activity_path(@tool), params: { nonce: "u1" }, as: :json
          end
        end
        assert_response :no_content
        assert_equal [ @other_user ], @tool.room.active_users
      end

      test "destroy broadcasts inactive when the only other recorded participant is stale" do
        @tool.room.record_participant!(@other_user, nonce: "u2", at: 3.minutes.ago)
        @tool.room.record_participant!(@user, nonce: "u1", at: Time.current)

        assert_broadcast_on("notifications:#{@other_user.id}", type: "room_activity", tool_id: @tool.id, active: false) do
          delete tool_room_activity_path(@tool), params: { nonce: "u1" }, as: :json
        end
        assert_response :no_content
        assert_empty @tool.room.active_users
      end

      test "does not notify muted collaborators" do
        @tool.collaborators.find_by(user: @other_user).update!(muted_at: Time.current)

        assert_no_broadcasts("notifications:#{@other_user.id}") do
          post tool_room_activity_path(@tool), params: { nonce: "call-1" }, as: :json
        end
      end

      test "requires tool access" do
        sign_out
        sign_in_as users(:two)
        inaccessible_tool = Tool.create!(name: "Private room", tool_type: tool_types(:room), owner: users(:one))

        post tool_room_activity_path(inaccessible_tool), params: { nonce: "call-1" }, as: :json

        assert_response :forbidden
      end

      test "requires authentication" do
        sign_out

        post tool_room_activity_path(@tool), params: { nonce: "call-1" }, as: :json

        assert_response :unauthorized
      end
    end
  end
end
