# frozen_string_literal: true

require "test_helper"

module Tools
  module Files
    class DeletionsControllerTest < ActionDispatch::IntegrationTest
      setup do
        @tool = tools(:my_files)
        @readme = file_items(:readme)
        @documents = file_folders(:documents)
        sign_in_as users(:one)
      end

      test "trashes the selected files and folders with everything in them, and offers undo" do
        subfolder, report = file_folders(:nested_folder), file_items(:report)

        post tool_files_deletion_path(@tool), params: { file_ids: [ @readme.id ], folder_ids: [ @documents.id ] },
          headers: { "Referer" => tool_files_url(@tool, view: "list") }

        assert_redirected_to tool_files_url(@tool, view: "list")
        assert @readme.reload.trashed?
        assert @documents.reload.trashed?
        assert subfolder.reload.trashed?
        assert report.reload.trashed?
        assert_not file_folders(:photos).reload.trashed?
        assert_not file_items(:photo).reload.trashed?
        assert_equal tool_files_restoration_path(@tool), flash[:undo]["url"]

        post flash[:undo]["url"], params: flash[:undo]["params"]
        assert_not @readme.reload.trashed?
        assert_not @documents.reload.trashed?
        assert_not subfolder.reload.trashed?
        assert_not report.reload.trashed?
      end

      test "leaves items of another tool alone" do
        planted = ::Files::Item.create!(tool: tools(:project_board), name: "planted.txt")

        post tool_files_deletion_path(@tool), params: { file_ids: [ @readme.id, planted.id ] }

        assert_redirected_to tool_files_path(@tool)
        assert @readme.reload.trashed?
        assert_not planted.reload.trashed?
      end

      test "a selection with nothing left to delete is not found" do
        post tool_files_deletion_path(@tool), params: { file_ids: [ 0 ] }

        assert_redirected_to root_path
        assert_equal "That item no longer exists.", flash[:alert]
      end

      test "someone without access to the tool deletes nothing" do
        sign_in_as users(:two)

        assert_no_difference -> { ::Files::Item.count } do
          post tool_files_deletion_path(@tool), params: { file_ids: [ @readme.id ], folder_ids: [ @documents.id ] }
        end

        assert_redirected_to root_path
      end
    end
  end
end
