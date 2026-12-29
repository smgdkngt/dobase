# frozen_string_literal: true

require "test_helper"

class ToolsControllerTest < ActionDispatch::IntegrationTest
  include ActionCable::TestHelper

  setup { sign_in_as users(:one) }

  test "index runs the same number of queries however many tools the user has" do
    add_tools = -> do
      3.times { |index| Tool.create!(name: "Owned #{index}", tool_type: tool_types(:docs), owner: users(:one)) }
      shared = Tool.create!(name: "Shared", tool_type: tool_types(:docs), owner: users(:two))
      shared.collaborators.create!(user: users(:one), role: "collaborator")
    end

    assert_queries_independent_of(add_tools) { get tools_path }
  end

  test "index offers settings only on the tools the user owns" do
    shared = Tool.create!(name: "Someone else's", tool_type: tool_types(:docs), owner: users(:two))
    shared.collaborators.create!(user: users(:one), role: "collaborator")

    get tools_path

    assert_response :success
    assert_select "div", text: /Someone else.s\s*Docs\s*Shared/
    assert_select "span", text: "Owner", count: users(:one).accessible_tools.count { |tool| tool.owned_by?(users(:one)) }
  end

  test "a leading emoji in a tool's name takes the icon's place in the sidebar" do
    tools(:project_board).update!(name: "🚀 Launch")

    get new_tool_path

    assert_select "[data-tool-id='#{tools(:project_board).id}'] .tool-emoji", text: "🚀"
    assert_select "[data-tool-id='#{tools(:project_board).id}'] .tool-emoji + span", text: "Launch"
  end

  test "the name field says an emoji becomes the icon, when adding a tool and in its settings" do
    get new_tool_path
    assert_select ".help-text", text: /Start with an emoji/, count: 2

    get edit_tool_path(tools(:project_board)), headers: { "Turbo-Frame" => "edit-tool-form" }
    assert_select ".help-text", text: /Start with an emoji/
  end

  test "every label on the new tool page, which renders the add tool modal too, has a field of its own" do
    get new_tool_path

    assert_response :success
    assert_labels_point_at_their_own_fields
  end

  test "every label in the tool settings has a field of its own" do
    get edit_tool_path(tools(:project_board)), headers: { "Turbo-Frame" => "edit-tool-form" }

    assert_response :success
    assert_labels_point_at_their_own_fields
  end

  test "the settings are a page of their own when a link names their tab, and the tool otherwise" do
    tool = mails_accounts(:primary).tool

    get edit_tool_path(tool, tab: "email")
    assert_response :success
    assert_select "[data-tabs-target=panel][data-tab=email]"

    get edit_tool_path(tool)
    assert_redirected_to tool_path(tool)
  end

  private

  # A label's `for` has to name exactly one field on the page: none means the label
  # does nothing, more than one means it may point at the wrong field.
  def assert_labels_point_at_their_own_fields
    labels = css_select("label[for]")
    assert_operator labels.size, :>=, 1

    labels.each do |label|
      assert_select "##{label["for"]}", count: 1, message: "label for=#{label["for"]} doesn't name exactly one field"
    end

    ids = css_select("input[id], select[id], textarea[id]").map { |field| field["id"] }
    assert_equal ids.uniq, ids, "the page has fields sharing an id"
  end

  test "adding a tool without a type says so in the dialog, and the page it was opened on stays" do
    assert_no_difference -> { Tool.count } do
      post tools_path, params: { dialog: "1", tool: { name: "Groceries" } }, as: :turbo_stream
    end

    assert_response :unprocessable_entity
    assert_select "turbo-stream[action=replace][target=new-tool-form] template" do
      assert_select ".flash-error", text: /Tool type must exist/
      assert_select "input[name='tool[name]'][value=Groceries]"
    end
  end

  test "adding a tool without a type on the page of its own says so on that page" do
    post tools_path, params: { tool: { name: "Groceries" } },
      headers: { "Accept" => "text/vnd.turbo-stream.html, text/html, application/xhtml+xml" }

    assert_response :unprocessable_entity
    assert_equal "text/html", response.media_type
    assert_includes response.body, "Tool type must exist"
  end

  test "the type of a tool to add is asked for before the form goes" do
    get tools_path

    assert_select "#new-tool-modal input[type=radio][name='tool[tool_type_id]'][required]", count: ToolType.enabled.count
    assert_select "#new-tool-modal input[type=radio][name='tool[tool_type_id]'][autofocus]", count: 1
  end

  test "a kind of tool that is switched off can't be made by its number either" do
    tool_types(:board).update!(enabled: false)

    assert_no_difference -> { Tool.count } do
      post tools_path, params: { tool: { tool_type_id: tool_types(:board).id, name: "Plans" } }
    end
    assert_response :unprocessable_entity
  end

  test "creating a tool without a name in HTML defaults to the localized tool type name" do
    users(:one).update!(locale: "nl")

    assert_difference -> { Tool.count }, 1 do
      post tools_path, params: { tool: { tool_type_id: tool_types(:board).id, name: "" } }
    end

    created = Tool.order(:id).last
    assert_equal "Bord", created.name
    assert_redirected_to tool_path(created)
  end

  test "creating a tool without a name through the JSON API still returns validation errors" do
    assert_no_difference -> { Tool.count } do
      post tools_path, params: { tool: { tool_type: "boards", name: "" } }, headers: api_headers(users(:one)), as: :json
    end

    assert_response :unprocessable_entity
    assert_includes response.parsed_body["errors"], "Name can't be blank"
  end

  test "tool settings delete confirmation includes tool name, content counts, and shared count" do
    tool = tools(:shared_board)
    column = boards(:shared).columns.create!(name: "Doing", position: 0)
    2.times { |i| column.cards.create!(title: "Card #{i}", position: i) }

    get edit_tool_path(tool), headers: { "Turbo-Frame" => "edit-tool-form" }

    assert_response :success
    assert_select "a[href='#{tool_path(tool)}'][data-turbo-confirm]", count: 2 do |links|
      links.each do |link|
        assert_equal "Delete Shared Board (2 cards, shared with 1 person)? You can restore it from Trash within 30 days.", link["data-turbo-confirm"]
      end
    end
  end

  test "deleting a shared tool notifies collaborators and broadcasts tool_deleted" do
    tool = tools(:shared_board)
    other = users(:two)

    assert_broadcast_on("notifications:#{other.id}", type: "tool_deleted", tool_id: tool.id, tool_name: tool.name, message: "User One deleted Shared Board") do
      delete tool_path(tool)
    end

    assert_redirected_to root_path
    assert tool.reload.deleted?
    notification = other.notifications.joins(:event).find_by(noticed_events: { type: "ToolDeletedNotifier" })
    assert notification
    assert_equal "User One deleted Shared Board", notification.message
  end
end
