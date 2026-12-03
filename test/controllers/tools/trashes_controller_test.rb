# frozen_string_literal: true

require "test_helper"

module Tools
  class TrashesControllerTest < ActionDispatch::IntegrationTest
    setup do
      @user = users(:one)
      @tool = tools(:my_docs)
      sign_in_as @user
    end

    test "destroying a tool moves it to trash, offers undo, and hides its routes" do
      delete tool_path(@tool)

      assert_redirected_to root_path
      assert_equal "#{@tool.name} moved to trash.", flash[:notice]
      assert_equal tool_restoration_path(@tool), flash[:undo]["url"]
      assert_equal "post", flash[:undo]["method"]
      assert @tool.reload.deleted?

      get tool_path(@tool), as: :json
      assert_response :not_found

      get tool_docs_path(@tool), as: :json
      assert_response :not_found
    end

    test "trash lists soft-deleted tools owned by the current user" do
      @tool.soft_delete!
      other = tools(:other_todos)
      other.soft_delete!

      get tools_trash_path

      assert_response :success
      assert_includes response.body, @tool.name
      assert_not_includes response.body, other.name
    end

    test "restoring a soft-deleted tool makes it accessible again" do
      @tool.soft_delete!

      post tool_restoration_path(@tool)

      assert_redirected_to tool_path(@tool)
      assert_equal "#{@tool.name} restored.", flash[:notice]
      assert @tool.reload.active?
    end

    test "purging a soft-deleted tool permanently deletes it" do
      @tool.soft_delete!

      assert_difference "Tool.count", -1 do
        delete tool_purge_path(@tool)
      end

      assert_redirected_to tools_trash_path
      assert_not Tool.exists?(@tool.id)
    end

    test "emptying tools trash permanently deletes all soft-deleted owned tools" do
      @tool.soft_delete!
      other_owned = tools(:my_todos)
      other_owned.soft_delete!
      someone_elses = tools(:other_todos)
      someone_elses.soft_delete!

      assert_difference "Tool.count", -2 do
        delete tools_trash_path
      end

      assert_redirected_to tools_trash_path
      assert_not Tool.exists?(@tool.id)
      assert_not Tool.exists?(other_owned.id)
      assert Tool.exists?(someone_elses.id)
    end

    test "a non-owner cannot restore or purge a soft-deleted tool" do
      shared = tools(:shared_docs)
      shared.soft_delete!
      sign_in_as users(:two)

      post tool_restoration_path(shared)
      assert_redirected_to tools_trash_path
      assert shared.reload.deleted?

      delete tool_purge_path(shared)
      assert_redirected_to tools_trash_path
      assert Tool.exists?(shared.id)

      post tool_restoration_path(shared, format: :json)
      assert_response :forbidden
      assert_equal "Only an owner can do this.", response.parsed_body["error"]
    end
  end
end
