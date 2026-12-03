# frozen_string_literal: true

require "test_helper"

class PurgeTrashedJobTest < ActiveJob::TestCase
  include ActionCable::TestHelper

  test "purges documents, folders, files, and tools older than 30 days and keeps newer ones" do
    old_doc = docs_documents(:meeting_notes)
    recent_doc = docs_documents(:project_plan)
    old_doc.trash!(at: 31.days.ago)
    recent_doc.trash!(at: 29.days.ago)

    old_folder = file_folders(:documents)
    old_report = file_items(:report)
    old_subfolder = file_folders(:nested_folder)
    old_folder.trash!(at: 31.days.ago)

    old_item = file_items(:readme)
    recent_item = file_items(:photo)
    old_item.trash!(at: 31.days.ago)
    recent_item.trash!(at: 29.days.ago)

    old_tool = tools(:my_todos)
    recent_tool = tools(:my_room)
    old_tool.soft_delete!(at: 31.days.ago)
    recent_tool.soft_delete!(at: 29.days.ago)

    PurgeTrashedJob.perform_now

    assert_not Docs::Document.exists?(old_doc.id)
    assert Docs::Document.exists?(recent_doc.id)

    assert_not Files::Folder.exists?(old_folder.id)
    assert_not Files::Folder.exists?(old_subfolder.id)
    assert_not Files::Item.exists?(old_report.id)
    assert_not Files::Item.exists?(old_item.id)
    assert Files::Item.exists?(recent_item.id)

    assert_not Tool.exists?(old_tool.id)
    assert Tool.exists?(recent_tool.id)
  end

  test "announces changes only on active tools that had items purged" do
    docs_tool = tools(:my_docs)
    files_tool = tools(:my_files)
    docs_pages = PresenceChannel.broadcasting_for(docs_tool)
    files_pages = PresenceChannel.broadcasting_for(files_tool)

    docs_documents(:meeting_notes).trash!(at: 29.days.ago)
    assert_no_broadcasts(docs_pages) { PurgeTrashedJob.perform_now }

    docs_documents(:project_plan).trash!(at: 31.days.ago)
    assert_broadcasts(docs_pages, 1) do
      assert_no_broadcasts(files_pages) do
        PurgeTrashedJob.perform_now
      end
    end
  end
end
