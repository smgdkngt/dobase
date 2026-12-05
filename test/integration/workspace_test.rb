# frozen_string_literal: true

require "test_helper"

# The tiling workspace (WorkspacesController, workspace_controller.js): the server
# draws the room, the browser keeps the tiles. It is how a wide window works unless
# the window is a phone's.
class WorkspaceTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    @files = tools(:my_files)
    sign_in_as @user
  end

  test "the workspace is a room for tiles, with the sidebar as its menu" do
    get workspace_path

    assert_response :success
    assert_select "body[data-workspace]"
    assert_select "[data-controller~='workspace'] #workspace-tiles[data-turbo-permanent]"
    assert_select "aside.sidebar"
    assert_select "meta[name='turbo-cache-control'][content='no-cache']"
    # There is no way out of it: this is how a wide window works
    assert_select "#sidebar-user-menu form[action='#{workspace_path}']", count: 0
  end

  test "an empty workspace opens with the tool you were last on, or your first one" do
    get workspace_path
    first = @user.ungrouped_tools.first || @user.accessible_tools.first
    assert_select "[data-controller~='workspace'][data-workspace-start-value='#{tool_path(first)}']"

    @user.update_column(:last_visited_path, tool_files_path(@files))
    get workspace_path
    assert_select "[data-controller~='workspace'][data-workspace-start-value='#{tool_files_path(@files)}']"

    @user.update_column(:last_visited_path, "/tools/#{tools(:other_calendar).id}/calendar")
    get workspace_path
    assert_select "[data-controller~='workspace'][data-workspace-start-value='#{tool_path(first)}']"
  end

  test "someone without tools is welcomed in the workspace as anywhere" do
    user = users(:two)
    Collaborator.where(user: user).delete_all
    sign_in_as user

    get workspace_path

    assert_select "[data-workspace-target='empty'] .welcome-picker", text: /Welcome to Dobase/
    assert_select "[data-workspace-target='empty'] form[action='#{tools_path}']", count: ToolType.enabled.count
  end

  test "the start page is the workspace" do
    @user.update_column(:last_visited_path, tool_files_path(@files))

    get root_path
    assert_redirected_to workspace_path
  end

  test "there is no asking for one tool at a time" do
    delete "/workspace"

    assert_response :not_found
  end

  test "a phone, and a window the workspace found too narrow, get one tool" do
    @user.update_column(:last_visited_path, tool_files_path(@files))

    get root_path, headers: { "User-Agent" => "Mozilla/5.0 (iPhone; CPU iPhone OS 26_2 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/26.2 Mobile/15E148 Safari/604.1" }
    assert_redirected_to tool_files_path(@files)

    get root_path(one: 1)
    assert_redirected_to tool_files_path(@files)
  end

  test "a tool opened by its address sends a wide window to the workspace with it" do
    get tool_files_path(@files, view: "list")

    assert_response :success
    assert_select "head script[src*='workspace_gate'][data-wide='#{workspace_path(open: tool_files_path(@files, view: "list"))}']"
  end

  test "the workspace hands a narrow window over to one tool" do
    get workspace_path

    assert_select "head script[src*='workspace_gate'][data-narrow='#{root_path(one: 1)}'][data-storage-key='dobase:workspace:#{@user.id}'][data-tools~='#{@files.id}']"
  end

  test "a tile never holds the workspace itself" do
    get workspace_path, headers: { "Sec-Fetch-Dest" => "iframe" }

    assert_redirected_to root_path
  end

  test "dismissing the workspace hint is persisted on the user" do
    get workspace_path
    assert_select "[data-controller~='workspace'][data-workspace-hint-dismissed-value='false']"

    delete workspace_hint_path, as: :json
    assert_response :no_content
    assert @user.reload.workspace_hint_dismissed?

    get workspace_path
    assert_select "[data-controller~='workspace'][data-workspace-hint-dismissed-value='true']"
  end

  test "an access token cannot dismiss the workspace hint" do
    delete workspace_hint_path, headers: api_headers(@user), as: :json

    assert_response :forbidden
    assert_not @user.reload.workspace_hint_dismissed?
  end

  test "workspace menu lists recent tools, keeps tools alphabetical with last-seen data, shows owner for duplicates, and includes launcher actions" do
    duplicate = Tool.create!(name: tools(:project_board).name, tool_type: tool_types(:board), owner: users(:two))
    duplicate.collaborators.create!(user: @user, role: "collaborator")

    @user.collaborations.update_all(last_seen_at: nil)
    tools(:my_todos).collaborators.find_by!(user: @user).update_column(:last_seen_at, 2.minutes.ago)
    tools(:my_files).collaborators.find_by!(user: @user).update_column(:last_seen_at, 1.minute.ago)

    get workspace_path
    assert_response :success

    assert_select ".menu-recent:not([hidden]) .menu-recent-item", count: 2
    recent_names = css_select(".menu-recent .menu-recent-item").map { |el| el["data-tool-name"] }
    assert_equal [ tools(:my_files).name, tools(:my_todos).name ], recent_names

    palette_tools = css_select(".menu-search-results [data-palette-tool-id]")
    assert_equal @user.accessible_tools.order(:name).pluck(:id), palette_tools.map { |el| el["data-palette-tool-id"].to_i }
    last_seen = palette_tools.to_h { |el| [ el["data-palette-tool-id"].to_i, el["data-last-seen"].to_i ] }
    assert_operator last_seen[tools(:my_files).id], :>, last_seen[tools(:my_todos).id]
    assert_operator last_seen[tools(:my_todos).id], :>, 0
    assert_equal 0, last_seen[tools(:project_board).id]

    assert_select ".menu-search-results [data-palette-tool-id='#{duplicate.id}']", text: /#{Regexp.escape(users(:two).name)}/
    assert_select ".menu-search-results [data-palette-tool-id='#{tools(:project_board).id}']", text: /#{Regexp.escape(@user.name)}/
    assert_select ".menu-search-results [data-palette-tool-id='#{tools(:my_files).id}']", text: /#{Regexp.escape(@user.name)}/, count: 0

    assert_select ".menu-search-results button[data-command='addTool']"
    assert_select ".menu-search-results button[data-command='reopen']"
    assert_select ".workspace-tile-menu[role='menu']"
    assert_select "template[data-workspace-target='tileTemplate']" do |templates|
      fragment = Nokogiri::HTML5.fragment(templates.first.inner_html)
      menu_button = fragment.at_css("[data-tile-menu]")
      assert menu_button
      assert_equal "menu", menu_button["aria-haspopup"]
      assert_equal "false", menu_button["aria-expanded"]
      assert fragment.at_css("[data-tile-zoom='alone']")
      assert fragment.at_css("[data-tile-zoom='back']")
      assert fragment.at_css("[data-tile-close]")
    end
  end

  test "recent tools row skips deleted tools and still fills up to five active tools" do
    @user.collaborations.update_all(last_seen_at: nil)
    active_tools = @user.accessible_tools.order(:id).limit(5).to_a
    assert_equal 5, active_tools.size
    active_tools.each_with_index do |tool, index|
      tool.collaborators.find_by!(user: @user).update_column(:last_seen_at, (index + 2).minutes.ago)
    end

    3.times do |i|
      gone = Tool.create!(name: "Gone #{i}", tool_type: tool_types(:todos), owner: @user)
      gone.collaborators.find_by!(user: @user).update_column(:last_seen_at, (10 - i).seconds.ago)
      gone.soft_delete!
    end

    get workspace_path
    assert_response :success

    recent_ids = css_select(".menu-recent .menu-recent-item").map { |el| el["data-palette-tool-id"].to_i }
    assert_equal active_tools.map(&:id), recent_ids
  end
end
