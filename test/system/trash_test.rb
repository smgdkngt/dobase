# frozen_string_literal: true

require "application_system_test_case"

class TrashTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    sign_in_as @user
  end

  test "document delete lives in the actions menu on show and edit, and Undo restores it" do
    tool = tools(:my_docs)
    document = docs_documents(:meeting_notes)

    visit edit_tool_docs_document_path(tool, document)
    wait_for_turbo
    assert_no_selector "a[title='Delete document'], button[title='Delete document']"
    assert_selector "button[aria-label='More actions']"

    visit tool_docs_document_path(tool, document)
    wait_for_turbo
    assert_no_selector "a[title='Delete document'], button[title='Delete document']"

    find("button[aria-label='More actions']").click
    find(".popover-menu [role=menuitem]", text: "Delete").click
    within("dialog#turbo-confirm-dialog[open]") { click_on "Delete" }

    assert_text "Document moved to trash."
    assert_no_selector "[data-document-id='#{document.id}']"
    assert document.reload.trashed?

    within(".flash-undo") { click_on "Undo" }

    assert_text "Document restored."
    assert_selector "[data-document-id='#{document.id}']"
    # What the answer says stays to be read, longer than an undone notice takes to go
    sleep 0.5
    assert_text "Document restored."
    assert_not document.reload.trashed?
  end

  test "docs trash restores a document and permanently deletes another" do
    tool = tools(:my_docs)
    kept = docs_documents(:meeting_notes)
    removed = docs_documents(:project_plan)
    kept.trash!
    removed.trash!

    visit tool_docs_path(tool)
    wait_for_turbo
    find("button[aria-label='More actions for #{tool.name}']").click
    find(".context-menu a[href='#{tool_docs_trash_path(tool)}']").click

    assert_selector "[data-trashed-document-id='#{kept.id}']"
    assert_selector "[data-trashed-document-id='#{removed.id}']"

    within("[data-trashed-document-id='#{kept.id}']") { click_on "Restore" }

    assert_text "Document restored."
    assert_not kept.reload.trashed?

    visit tool_docs_trash_path(tool)
    wait_for_turbo
    within("[data-trashed-document-id='#{removed.id}']") do
      find("a[title='Delete forever']").click
    end
    within("dialog#turbo-confirm-dialog[open]") { click_on "Delete forever" }

    assert_text "Document permanently deleted."
    assert_text "Trash is empty"
    assert_not ::Docs::Document.exists?(removed.id)
  end

  test "deleting selected files offers Undo that restores folder and contents, and files trash empties" do
    tool = tools(:my_files)
    documents = file_folders(:documents)
    readme = file_items(:readme)
    report = file_items(:report)

    visit tool_files_path(tool)
    wait_for_turbo
    find("[data-item-type='folder'][data-item-id='#{documents.id}']").click
    find("[data-item-type='file'][data-item-id='#{readme.id}']").click(:meta)

    click_on "Delete"
    within("dialog#turbo-confirm-dialog[open]") { click_on "Delete" }

    assert_text "2 items moved to trash."
    assert documents.reload.trashed?
    assert report.reload.trashed?
    assert readme.reload.trashed?

    within(".flash-undo") { click_on "Undo" }

    assert_text "Undone."
    assert_selector "[data-item-type='folder'][data-item-id='#{documents.id}']"
    assert_selector "[data-item-type='file'][data-item-id='#{readme.id}']"
    assert_not documents.reload.trashed?
    assert_not report.reload.trashed?
    assert_not readme.reload.trashed?

    documents.trash!
    readme.trash!

    visit tool_files_trash_path(tool)
    wait_for_turbo
    assert_selector "[data-trashed-folder-id='#{documents.id}']"
    assert_selector "[data-trashed-file-id='#{readme.id}']"

    click_on "Empty Trash"
    within("dialog#turbo-confirm-dialog[open]") { click_on "Empty trash" }

    assert_text "Trash emptied."
    assert_text "Trash is empty"
    assert_not ::Files::Folder.exists?(documents.id)
    assert_not ::Files::Item.exists?(report.id)
    assert_not ::Files::Item.exists?(readme.id)
  end

  test "deleting a tool moves it to trash with Undo, and tools trash restores or purges it" do
    tool = tools(:my_todos)
    visit tool_path(tool)
    wait_for_turbo
    wait_for_stimulus "sidebar"

    find("[data-action~='click->sidebar#editTool'][data-tool-id='#{tool.id}']", visible: :all).execute_script("this.click()")
    within("dialog#edit-tool-modal[open]") { click_on "Delete" }
    within("dialog#turbo-confirm-dialog[open]") { click_on "Delete" }

    assert_text "#{tool.name} moved to trash."
    assert tool.reload.deleted?

    within(".flash-undo") { click_on "Undo" }

    assert_text "#{tool.name} restored."
    assert tool.reload.active?

    tool.soft_delete!
    visit tools_trash_path
    wait_for_turbo
    assert_selector "[data-trashed-tool-id='#{tool.id}']"

    within("[data-trashed-tool-id='#{tool.id}']") do
      find("a[title='Delete forever']").click
    end
    within("dialog#turbo-confirm-dialog[open]") { click_on "Delete forever" }

    assert_text "#{tool.name} permanently deleted."
    assert_not Tool.exists?(tool.id)
  end
end
