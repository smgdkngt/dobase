# frozen_string_literal: true

require "test_helper"

class ToolTrashTest < ActiveSupport::TestCase
  setup do
    @user = users(:one)
    @docs = tools(:my_docs)
    @files = tools(:my_files)
  end

  test "soft_delete! hides a tool from accessible_tools, sidebar_tools, and deleted_owned_tools lists it" do
    @docs.soft_delete!

    assert @docs.deleted?
    assert_not @docs.active?
    assert_not_includes @user.accessible_tools, @docs
    assert_not_includes @user.sidebar_tools, @docs
    assert_includes @user.deleted_owned_tools, @docs

    @docs.restore!

    assert @docs.active?
    assert_includes @user.accessible_tools, @docs
    assert_includes @user.sidebar_tools, @docs
    assert_not_includes @user.deleted_owned_tools, @docs
  end

  test "workspace search excludes trashed documents, files, folders, and deleted tools" do
    document = docs_documents(:meeting_notes)
    readme = file_items(:readme)
    folder = file_folders(:documents)

    assert_includes WorkspaceSearch.new(@user, document.title).hits.map(&:title), document.title
    assert_includes WorkspaceSearch.new(@user, readme.name).hits.map(&:title), readme.name
    assert_includes WorkspaceSearch.new(@user, folder.name).hits.map(&:title), folder.name

    document.trash!
    readme.trash!
    folder.trash!

    assert_not_includes WorkspaceSearch.new(@user, document.title).hits.map(&:title), document.title
    assert_not_includes WorkspaceSearch.new(@user, readme.name).hits.map(&:title), readme.name
    assert_not_includes WorkspaceSearch.new(@user, folder.name).hits.map(&:title), folder.name

    document.restore!
    @docs.soft_delete!

    assert_not_includes WorkspaceSearch.new(@user, document.title).hits.map(&:title), document.title
  end

  test "events and invitations respect soft-deleted tools" do
    event = Event.record("file.created", tool: @files, name: "hello.txt")
    invitation = @files.invitations.create!(email: "newperson@example.com", invited_by: @user)

    assert_includes Event.visible_to(@user), event
    assert invitation.acceptable?

    @files.soft_delete!

    assert_not_includes Event.visible_to(@user), event
    assert_not invitation.reload.acceptable?
  end

  test "unread_tool_ids_for ignores deleted tools and trashed documents or files" do
    @docs.collaborators.find_by!(user: @user).update_column(:last_seen_at, 2.days.ago)
    @docs.documents.update_all(updated_at: 3.days.ago)
    fresh = @docs.documents.create!(title: "Fresh", created_by: users(:two))
    assert_includes Tool.unread_tool_ids_for(@user), @docs.id

    fresh.trash!
    assert_not_includes Tool.unread_tool_ids_for(@user), @docs.id

    fresh.restore!
    assert_includes Tool.unread_tool_ids_for(@user), @docs.id

    @docs.soft_delete!
    assert_not_includes Tool.unread_tool_ids_for(@user), @docs.id
  end
end
