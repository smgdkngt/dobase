# frozen_string_literal: true

require "test_helper"

module Tools
  class DocsControllerTest < ActionDispatch::IntegrationTest
    setup do
      sign_in_as users(:one)
      @tool = tools(:my_docs)
    end

    test "show renders documents index" do
      get tool_docs_path(@tool)

      assert_response :success
      assert_includes response.body, "Meeting Notes"
      assert_includes response.body, "Project Plan"
    end

    test "show defaults to the list" do
      get tool_docs_path(@tool)

      assert_response :success
      assert_select "[data-document-edited-at]"
    end

    test "the list has a place beside it to read a document in, and the grid has not" do
      get tool_docs_path(@tool)
      assert_select ".tool-layout[data-docs-focus=list] .docs-split .docs-list-pane .docs-row"
      assert_select ".docs-reader", text: "Pick a document to read it here."
      assert_select ".docs-row[aria-current]", count: 0

      get tool_docs_path(@tool, view: "grid")
      assert_select ".docs-split", count: 0
      assert_select "[data-docs-focus]", count: 0
    end

    test "show can switch to list view" do
      get tool_docs_path(@tool, view: "list")

      assert_response :success
      assert_select "[data-document-edited-at]"
    end

    test "show paginates 30 documents per page" do
      32.times do |index|
        @tool.documents.create!(
          title: format("Note %02d", index),
          content: "<p>Body #{index}</p>",
          last_edited_at: index.minutes.ago
        )
      end

      get tool_docs_path(@tool)
      assert_response :success
      assert_select "[data-document-id]", 30
      assert_select "nav[aria-label='Pages']"
      assert_select "a[title='Next page']"
      assert_select "a[title='Previous page']", 0

      get tool_docs_path(@tool, page: 2)
      assert_response :success
      assert_select "[data-document-id]", @tool.documents.active.count - 30
      assert_select "a[title='Previous page']"
      assert_select "a[title='Next page']", 0

      get tool_docs_path(@tool, page: 999)
      assert_response :success
      assert_select "[data-document-id]", @tool.documents.active.count - 30
    end

    test "show filters by title and body and preserves query on view links" do
      @tool.documents.create!(title: "Architecture", content: "<p>SQLite and Rails</p>")
      @tool.documents.create!(title: "Retrospective", content: "<p>Action items for sprint</p>")

      get tool_docs_path(@tool, q: "sqlite")
      assert_response :success
      assert_select "[data-document-id]", 1
      assert_includes response.body, "Architecture"
      assert_not_includes response.body, "Retrospective"
      assert_select ".tool-topbar-more a[href*='view=grid'][href*='q=sqlite']", text: "Grid view"
      assert_select "a", text: "Clear"

      get tool_docs_path(@tool, q: "nonexistent-term-xyz")
      assert_response :success
      assert_select "[data-document-id]", 0
      assert_includes response.body, "No results found"
    end

    test "show renders stored previews without querying action_text_rich_texts" do
      @tool.documents.destroy_all
      @tool.documents.create!(title: "Cached Note", content: "<p>Stored preview body</p>")

      queries = []
      callback = ->(*, payload) { queries << payload[:sql] if payload[:sql] }
      ActiveSupport::Notifications.subscribed(callback, "sql.active_record") do
        get tool_docs_path(@tool, view: "grid")
        get tool_docs_path(@tool, view: "list")
      end

      assert_empty queries.grep(/action_text_rich_texts/)
    end

    test "requires authentication" do
      sign_out

      get tool_docs_path(@tool)

      assert_redirected_to new_session_path
    end
  end
end
