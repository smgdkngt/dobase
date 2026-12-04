# frozen_string_literal: true

require "test_helper"

module Tools
  class RoomsControllerTest < ActionDispatch::IntegrationTest
    setup do
      sign_in_as users(:one)
      @tool = tools(:my_room)
    end

    test "show renders room with pre-join toggles" do
      get tool_room_path(@tool)
      assert_response :success
      assert_select "[data-room-target='preJoinMicButton'][aria-pressed='true']"
      assert_select "[data-room-target='preJoinCameraButton'][aria-pressed='true']"
      assert_select "[data-room-target='participantCount']", text: "0 participants"
      assert_select "[data-room-target='preJoinRoster'].hidden"
      assert_select ".sidebar-tool-item[data-tool-id='#{@tool.id}'][data-in-call]", count: 0
    end

    test "show renders active participants and sidebar data-in-call from the server" do
      marcus = User.create!(first_name: "Marcus", last_name: "Bell", email_address: "marcus@example.com", password: "password123")
      priya = User.create!(first_name: "Priya", last_name: "Nair", email_address: "priya@example.com", password: "password123")
      @tool.room.record_participant!(marcus)
      @tool.room.record_participant!(priya)

      get tool_room_path(@tool)
      assert_response :success
      assert_select ".sidebar-tool-item[data-tool-id='#{@tool.id}'][data-in-call]"
      assert_select "[data-room-target='participantCount']", text: "2 participants"
      assert_select "[data-room-target='preJoinRoster']:not(.hidden)"
      assert_select "[data-room-target='preJoinRosterText']", text: "Marcus and Priya are in the call"
      assert_select "[data-room-target='participantListBody'] .room-participant-row-name", text: "Marcus Bell"
      assert_select "[data-room-target='participantListBody'] .room-participant-row-name", text: "Priya Nair"
    end

    test "show excludes the current user from pre-join roster and sidebar data-in-call" do
      @tool.room.record_participant!(users(:one), nonce: "my-other-device")

      get tool_room_path(@tool)
      assert_response :success
      assert_select ".sidebar-tool-item[data-tool-id='#{@tool.id}'][data-in-call]", count: 0
      assert_select "[data-room-target='participantCount']", text: "0 participants"
      assert_select "[data-room-target='preJoinRoster'].hidden"

      marcus = User.create!(first_name: "Marcus", last_name: "Bell", email_address: "marcus-self@example.com", password: "password123")
      @tool.room.record_participant!(marcus, nonce: "marcus-device")

      get tool_room_path(@tool)
      assert_response :success
      assert_select ".sidebar-tool-item[data-tool-id='#{@tool.id}'][data-in-call]"
      assert_select "[data-room-target='participantCount']", text: "1 participant"
      assert_select "[data-room-target='preJoinRoster']:not(.hidden)"
      assert_select "[data-room-target='preJoinRosterText']", text: "Marcus is in the call"
    end

    test "sidebar renders data-in-call on other pages when a call is active and clears it when stale" do
      @tool.room.record_participant!(users(:two), at: Time.current)

      get tool_files_path(tools(:my_files))
      assert_response :success
      assert_select ".sidebar-tool-item[data-tool-id='#{@tool.id}'][data-in-call]"

      travel 121.seconds do
        get tool_files_path(tools(:my_files))
        assert_response :success
        assert_select ".sidebar-tool-item[data-tool-id='#{@tool.id}'][data-in-call]", count: 0
      end
    end

    test "requires authentication" do
      sign_out
      get tool_room_path(@tool)
      assert_redirected_to new_session_path
    end
  end
end
