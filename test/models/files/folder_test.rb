# frozen_string_literal: true

require "test_helper"

module Files
  class FolderTest < ActiveSupport::TestCase
    setup do
      @documents = file_folders(:documents)
      @photos = file_folders(:photos)
      @subfolder = file_folders(:nested_folder)
    end

    test "moving a folder moves its whole subtree down with it" do
      grandchild = @documents.tool.file_folders.create!(name: "Deeper", parent: @subfolder)

      @documents.update!(parent: @photos)

      assert_equal 1, @documents.reload.depth
      assert_equal 2, @subfolder.reload.depth
      assert_equal 3, grandchild.reload.depth
    end

    test "moving a folder back to the top raises its subtree with it" do
      @documents.update!(parent: @photos)
      @documents.update!(parent: nil)

      assert_equal 0, @documents.reload.depth
      assert_equal 1, @subfolder.reload.depth
    end

    test "a subtree can't be moved past the maximum depth" do
      @photos.update_column(:depth, ::Files::Folder::MAX_DEPTH - 2)

      assert_not @documents.update(parent: @photos)
      assert_equal 0, @documents.reload.depth
    end

    test "trash! cascades to subfolders and files and trashed_roots returns only top-level trashed entries" do
      report = file_items(:report)
      nested_file = @documents.tool.file_items.create!(name: "deep.txt", folder: @subfolder)

      @documents.trash!

      assert @documents.reload.trashed?
      assert @subfolder.reload.trashed?
      assert report.reload.trashed?
      assert nested_file.reload.trashed?
      assert_equal [ @documents ], @documents.tool.file_folders.trashed_roots.to_a
      assert_empty @documents.tool.file_items.trashed_roots
    end

    test "restore! restores descendants trashed together while keeping earlier-trashed descendants in trash" do
      report = file_items(:report)
      earlier = 2.hours.ago.change(usec: 0)
      report.trash!(at: earlier)
      @documents.trash!(at: 1.hour.ago.change(usec: 0))

      @documents.restore!

      assert_not @documents.reload.trashed?
      assert_not @subfolder.reload.trashed?
      assert report.reload.trashed?
      assert_equal [ report ], @documents.tool.file_items.trashed_roots.to_a
    end

    test "restoring a subfolder whose parent is still trashed moves it to root" do
      @documents.trash!

      @subfolder.reload.restore!

      assert_not @subfolder.reload.trashed?
      assert_nil @subfolder.parent_id
      assert_equal 0, @subfolder.depth
      assert @documents.reload.trashed?
    end

    test "restoring a file whose folder is still trashed moves it to root" do
      report = file_items(:report)
      @documents.trash!

      report.reload.restore!

      assert_not report.reload.trashed?
      assert_nil report.folder_id
      assert @documents.reload.trashed?
    end
  end
end
