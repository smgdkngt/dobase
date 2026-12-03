# frozen_string_literal: true

require "test_helper"

module Tools
  module Docs
    class TrashesControllerTest < ActionDispatch::IntegrationTest
      setup do
        @user = users(:one)
        @tool = tools(:my_docs)
        @document = docs_documents(:meeting_notes)
        sign_in_as @user
      end

      test "destroying a document moves it to trash, offers undo, and hides it from normal routes" do
        delete tool_docs_document_path(@tool, @document)

        assert_redirected_to tool_docs_path(@tool)
        assert_equal "Document moved to trash.", flash[:notice]
        assert_equal tool_docs_document_restoration_path(@tool, @document), flash[:undo]["url"]
        assert_equal "post", flash[:undo]["method"]
        assert @document.reload.trashed?

        get tool_docs_document_path(@tool, @document), as: :json
        assert_response :not_found

        get edit_tool_docs_document_path(@tool, @document)
        assert_redirected_to root_path
      end

      test "trash lists trashed documents and hides active ones" do
        @document.trash!

        get tool_docs_trash_path(@tool)

        assert_response :success
        assert_includes response.body, @document.title
        assert_not_includes response.body, docs_documents(:project_plan).title
      end

      test "restoring a trashed document returns it to the tool" do
        @document.trash!

        post tool_docs_document_restoration_path(@tool, @document)

        assert_redirected_to tool_docs_path(@tool)
        assert_equal "Document restored.", flash[:notice]
        assert_not @document.reload.trashed?
      end

      test "purging a trashed document permanently deletes it" do
        @document.trash!

        assert_difference "::Docs::Document.count", -1 do
          delete tool_docs_document_purge_path(@tool, @document)
        end

        assert_redirected_to tool_docs_trash_path(@tool)
        assert_not ::Docs::Document.exists?(@document.id)
      end

      test "emptying docs trash permanently deletes only trashed documents" do
        @document.trash!
        active_doc = docs_documents(:project_plan)

        assert_difference "::Docs::Document.count", -1 do
          delete tool_docs_trash_path(@tool)
        end

        assert_redirected_to tool_docs_trash_path(@tool)
        assert_not ::Docs::Document.exists?(@document.id)
        assert ::Docs::Document.exists?(active_doc.id)
      end
    end
  end
end
