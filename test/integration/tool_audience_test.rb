# frozen_string_literal: true

require "test_helper"

class ToolAudienceTest < ActionDispatch::IntegrationTest
  SETTINGS_FRAME = { "Turbo-Frame" => "edit-tool-form" }.freeze

  setup do
    @owner = users(:one)
    @collaborator = users(:two)
    @private_board = tools(:project_board)
    @shared_board = tools(:shared_board)
  end

  test "sidebar marks shared tools and leaves private tools unmarked" do
    sign_in_as @owner
    get tools_path

    assert_response :success
    assert_select "[data-tool-id='#{@shared_board.id}'] .sidebar-tool-shared[title='Shared with 1 other']", count: 1
    assert_select "[data-tool-id='#{@private_board.id}'] .sidebar-tool-shared", count: 0
    assert_select ".sidebar-tool-menu-btn[data-tool-id='#{@shared_board.id}'][data-tool-name='#{@shared_board.name}']", count: 1
  end

  test "private tool topbar shows Private pill opening collaborators tab" do
    sign_in_as @owner
    get tool_board_path(@private_board)

    assert_response :success
    assert_select "button.tool-audience.tool-audience-private[data-tool-settings-tool-id-value='#{@private_board.id}'][data-tool-settings-tool-name-value='#{@private_board.name}'][data-tool-settings-tab-value='collaborators']" do
      assert_select ".tool-audience-private-label", text: "Private"
      assert_select ".tool-member-face", count: 0
    end
  end

  test "shared tool topbar shows other members' faces excluding self with overflow" do
    sign_in_as @owner
    4.times do |i|
      extra = User.create!(first_name: "Colleague", last_name: "#{i}", email_address: "audience-#{i}@example.com", password: "password123")
      @shared_board.collaborators.create!(user: extra, role: "collaborator")
    end

    get tool_board_path(@shared_board)

    assert_response :success
    assert_select "button.tool-audience.tool-audience-shared[data-tool-settings-tab-value='collaborators'][aria-label='Shared with 5 others'][data-presence-target='audience'][data-presence-base-label='Shared with 5 others'][data-presence-here-label='Others here now']" do
      assert_select ".presence-facepile[aria-live]", count: 0
      assert_select ".tool-member-face", count: 4
      assert_select ".tool-member-face[data-presence-user-id='#{@owner.id}']", count: 0
      assert_select ".tool-member-more[data-presence-user-ids='#{@collaborator.id}']", text: "+1"
    end
  end

  test "every tool type renders the audience indicator in its topbar" do
    sign_in_as @owner

    [
      tool_board_path(@private_board),
      tool_todo_path(tools(:my_todos)),
      tool_docs_path(tools(:my_docs)),
      tool_files_path(tools(:my_files)),
      tool_calendar_path(tools(:my_calendar)),
      tool_mails_path(tools(:my_mail)),
      tool_room_path(tools(:my_room))
    ].each do |path|
      get path
      assert_response :success, "expected success for #{path}"
      assert_select "button.tool-audience", count: 1, message: "expected .tool-audience on #{path}"
    end
  end

  test "non-tool topbar pages do not render a tool audience indicator" do
    sign_in_as @owner
    get assigned_path

    assert_response :success
    assert_select "button.tool-audience", count: 0
  end

  test "collaborators tab badge counts only other members and pending invitations" do
    sign_in_as @owner

    get edit_tool_path(@private_board), headers: SETTINGS_FRAME
    assert_response :success
    assert_select "button[data-tab='collaborators'] .badge", count: 0

    @private_board.invitations.create!(email: "pending@example.com", invited_by: @owner)
    get edit_tool_path(@private_board), headers: SETTINGS_FRAME
    assert_select "button[data-tab='collaborators'] .badge", text: "1"

    get edit_tool_path(@shared_board), headers: SETTINGS_FRAME
    assert_select "button[data-tab='collaborators'] .badge", text: "1"

    @shared_board.invitations.create!(email: "another@example.com", invited_by: @owner)
    get edit_tool_path(@shared_board), headers: SETTINGS_FRAME
    assert_select "button[data-tab='collaborators'] .badge", text: "2"
  end

  test "collaborator sees read-only name with explanation and no save button in tool settings" do
    sign_in_as @collaborator
    get edit_tool_path(@shared_board), headers: SETTINGS_FRAME

    assert_response :success
    assert_select "[data-modal-title='#{@shared_board.name}']", count: 1
    assert_select "[data-tab='settings'] input[name='tool[name]']", count: 0
    assert_select "[data-tab='settings'] button", text: "Save Changes", count: 0
    assert_select "[data-tab='settings']", text: /#{Regexp.escape(@shared_board.name)}/
    assert_select "[data-tab='settings'] .help-text", text: "Only owners can rename this tool."
    assert_select ".edit-modal-tabs a.tab-danger[href='#{leave_tool_collaborators_path(@shared_board)}'] span", text: "Leave"
  end

  test "owner sees editable name and save button and tool name in standalone edit page" do
    sign_in_as @owner
    get edit_tool_path(@shared_board, tab: "settings")

    assert_response :success
    assert_select ".card-header h2", text: @shared_board.name
    assert_select "[data-modal-title='#{@shared_board.name}']", count: 1
    assert_select "[data-tab='settings'] input[name='tool[name]'][value='#{@shared_board.name}']", count: 1
    assert_select "[data-tab='settings'] button", text: "Save Changes", count: 1
    assert_select "[data-tab='settings'] .help-text", text: "Only owners can rename this tool.", count: 0
  end
end
