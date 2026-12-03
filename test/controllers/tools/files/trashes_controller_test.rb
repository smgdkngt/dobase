# frozen_string_literal: true

require "test_helper"

module Tools
  module Files
    class TrashesControllerTest < ActionDispatch::IntegrationTest
      setup do
        @user = users(:one)
        @tool = tools(:my_files)
        @folder = file_folders(:documents)
        @file = file_items(:readme)
        sign_in_as @user
      end

      test "destroying a file moves it to trash and offers undo" do
        delete tool_files_item_path(@tool, @file)

        assert_redirected_to tool_files_path(@tool)
        assert_equal "File moved to trash.", flash[:notice]
        assert_equal tool_files_item_restoration_path(@tool, @file), flash[:undo]["url"]
        assert @file.reload.trashed?

        get tool_files_item_path(@tool, @file), as: :json
        assert_response :not_found
      end

      test "destroying a folder moves it and its contents to trash and offers undo" do
        report = file_items(:report)
        subfolder = file_folders(:nested_folder)

        delete tool_files_folder_path(@tool, @folder)

        assert_redirected_to tool_files_path(@tool)
        assert_equal "Folder moved to trash.", flash[:notice]
        assert_equal tool_files_folder_restoration_path(@tool, @folder), flash[:undo]["url"]
        assert @folder.reload.trashed?
        assert subfolder.reload.trashed?
        assert report.reload.trashed?
      end

      test "trash lists top-level trashed folders and files" do
        @folder.trash!
        @file.trash!

        get tool_files_trash_path(@tool)

        assert_response :success
        assert_includes response.body, @folder.name
        assert_includes response.body, @file.name
        assert_not_includes response.body, file_items(:report).name
        assert_not_includes response.body, file_folders(:photos).name
      end

      test "restoring a file and folder restores them from trash" do
        @folder.trash!
        @file.trash!

        post tool_files_folder_restoration_path(@tool, @folder)
        assert_redirected_to tool_files_path(@tool)
        assert_not @folder.reload.trashed?
        assert_not file_items(:report).reload.trashed?

        post tool_files_item_restoration_path(@tool, @file)
        assert_redirected_to tool_files_path(@tool)
        assert_not @file.reload.trashed?
      end

      test "bulk restoration restores multiple trashed folders and files" do
        @folder.trash!
        @file.trash!

        post tool_files_restoration_path(@tool), params: { folder_ids: [ @folder.id ], file_ids: [ @file.id ] }

        assert_redirected_to tool_files_path(@tool)
        assert_equal "Undone.", flash[:notice]
        assert_not @folder.reload.trashed?
        assert_not file_items(:report).reload.trashed?
        assert_not @file.reload.trashed?
      end

      test "bulk restoration alerts when nothing remains in trash" do
        post tool_files_restoration_path(@tool), params: { file_ids: [ @file.id ] }

        assert_redirected_to tool_files_path(@tool)
        assert_equal "That can't be undone any more.", flash[:alert]
      end

      test "purging a trashed file and folder permanently deletes them" do
        @file.trash!
        assert_difference "::Files::Item.count", -1 do
          delete tool_files_item_purge_path(@tool, @file)
        end
        assert_redirected_to tool_files_trash_path(@tool)

        @folder.trash!
        assert_difference "::Files::Folder.count", -2 do
          delete tool_files_folder_purge_path(@tool, @folder)
        end
        assert_redirected_to tool_files_trash_path(@tool)
      end

      test "emptying files trash permanently deletes only trashed items and folders" do
        @folder.trash!
        @file.trash!
        active_folder = file_folders(:photos)
        active_file = file_items(:photo)

        delete tool_files_trash_path(@tool)

        assert_redirected_to tool_files_trash_path(@tool)
        assert_not ::Files::Folder.exists?(@folder.id)
        assert_not ::Files::Item.exists?(@file.id)
        assert ::Files::Folder.exists?(active_folder.id)
        assert ::Files::Item.exists?(active_file.id)
      end
    end
  end
end
