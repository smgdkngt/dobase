# frozen_string_literal: true

require "test_helper"

module Tools
  module Docs
    class DocumentsControllerTest < ActionDispatch::IntegrationTest
      setup do
        sign_in_as users(:one)
        @tool = tools(:my_docs)
      end

      test "create creates new document and redirects to edit" do
        assert_difference "::Docs::Document.count", 1 do
          post tool_docs_documents_path(@tool)
        end

        document = ::Docs::Document.last
        assert_redirected_to edit_tool_docs_document_path(@tool, document)
        assert_equal "Untitled", document.title
        assert_equal @tool, document.tool
      end

      test "an open document has the tool's documents beside it, itself marked" do
        document = docs_documents(:meeting_notes)
        get tool_docs_document_path(@tool, document)

        assert_response :success
        assert_select ".docs-list-pane a[aria-current=page][href='#{tool_docs_document_path(@tool, document)}']", count: 1
        assert_select ".docs-list-pane a[aria-current]", count: 1
        @tool.documents.active.where.not(id: document.id).find_each do |other|
          assert_select ".docs-list-pane a[href='#{tool_docs_document_path(@tool, other)}']"
        end
        assert_select ".docs-list-pane a[href='#{tool_docs_path(@tool, page: 2)}']", count: 0
      end

      test "an open document's list says where the rest are when there are more than a page" do
        Tools::DocsController::PER_PAGE.times { |index| @tool.documents.create!(title: "Note #{index}", last_edited_at: index.minutes.ago) }
        get tool_docs_document_path(@tool, docs_documents(:meeting_notes))

        assert_select ".docs-list-pane .docs-row", count: Tools::DocsController::PER_PAGE
        assert_select ".docs-list-pane a[href='#{tool_docs_path(@tool, page: 2)}']", text: "All documents"
      end

      test "an empty document still has somewhere for a live edit to land" do
        get tool_docs_document_path(@tool, docs_documents(:empty_document))

        assert_response :success
        assert_select "[data-document-viewer-target=content]"
        assert_select "[data-document-viewer-target=content]", text: /This document is empty/
      end

      test "saving a document without changing it leaves who edited it last, and when" do
        document = docs_documents(:meeting_notes)
        document.update!(content: "<p>As it was</p>")
        yesterday = 1.day.ago.change(usec: 0)
        document.update_columns(updated_by_id: users(:two).id, last_edited_at: yesterday, updated_at: yesterday)

        patch tool_docs_document_path(@tool, document), params: { docs_document: { title: document.title, content: document.content.body.to_html } }, as: :json

        assert_response :success
        document.reload
        assert_equal [ users(:two), yesterday, yesterday ], [ document.updated_by, document.last_edited_at, document.updated_at ]
      end

      test "saving a changed text records who edited it" do
        document = docs_documents(:meeting_notes)
        document.update_columns(updated_by_id: users(:two).id, last_edited_at: 1.day.ago)

        patch tool_docs_document_path(@tool, document), params: { docs_document: { title: document.title, content: "<p>New words</p>" } }, as: :json

        assert_response :success
        assert_equal users(:one), document.reload.updated_by
        assert_in_delta Time.current, document.last_edited_at, 5
      end

      test "requires authentication" do
        sign_out

        assert_no_difference "::Docs::Document.count" do
          post tool_docs_documents_path(@tool)
        end

        assert_redirected_to new_session_path
      end

      test "show as markdown returns text/markdown inline and as attachment when downloading" do
        document = docs_documents(:meeting_notes)
        document.update!(title: "Launch: Plan/Notes", content: "<h2>Goals</h2><p>Ship <strong>today</strong></p>")

        get tool_docs_document_path(@tool, document, format: :md)

        assert_response :success
        assert_equal "text/markdown", response.media_type
        assert_includes response.headers["Content-Disposition"], "inline"
        assert_includes response.headers["Content-Disposition"], "Launch Plan Notes.md"
        assert_equal "# Launch: Plan/Notes\n\n## Goals\n\nShip **today**\n", response.body

        get tool_docs_document_path(@tool, document, format: :md, download: 1)

        assert_response :success
        assert_equal "text/markdown", response.media_type
        assert_includes response.headers["Content-Disposition"], "attachment"
      end

      test "show as downloadable html returns a standalone html file without marking notifications read" do
        document = docs_documents(:meeting_notes)
        document.update!(content: "<h2>Overview</h2><p>Details here</p>")
        other = users(:two)
        @tool.collaborators.create!(user: other, role: "collaborator")
        DocumentCreatedNotifier.with(document: document, creator: other, tool: @tool).deliver(users(:one))

        assert_no_difference -> { users(:one).notifications.unread.count } do
          get tool_docs_document_path(@tool, document, format: :html, download: 1)
        end

        assert_response :success
        assert_equal "text/html", response.media_type
        assert_includes response.headers["Content-Disposition"], "attachment"
        assert_includes response.headers["Content-Disposition"], "Meeting Notes.html"
        assert_includes response.body, "<!DOCTYPE html>"
        assert_includes response.body, "<h1>Meeting Notes</h1>"
        assert_includes response.body, "<h2>Overview</h2>"
        assert_not_includes response.body, "sidebar"
      end

      test "show as downloadable html links attachments to access-checked download urls" do
        pdf_blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new("pdf bytes"), filename: "budget.pdf", content_type: "application/pdf")
        image_blob = ActiveStorage::Blob.create_and_upload!(io: file_fixture("sample.png").open, filename: "photo.png", content_type: "image/png")
        document = docs_documents(:meeting_notes)
        document.update!(
          content: "<p>Files:</p>#{ActionText::Attachment.from_attachable(pdf_blob).to_html}#{ActionText::Attachment.from_attachable(image_blob).to_html}"
        )
        document.reload
        attachments = document.rich_text_content.embeds.attachments.index_by(&:blob_id)

        get tool_docs_document_path(@tool, document, format: :html, download: 1)

        assert_response :success
        pdf_url = tool_file_download_url(@tool, attachments.fetch(pdf_blob.id))
        image_url = tool_file_download_url(@tool, attachments.fetch(image_blob.id))
        parsed = Nokogiri::HTML5.parse(response.body)
        links = parsed.css("article a").to_h { |link| [ link.text, link["href"] ] }
        assert_equal({ "budget.pdf" => pdf_url, "photo.png" => image_url }, links)
        assert_not_includes response.body, "action-text-attachment"

        get pdf_url
        assert_response :redirect
        assert_includes response.location, "disposition=attachment"
      ensure
        pdf_blob&.purge
        image_blob&.purge
      end

      test "show and edit render the actions menu, table of contents shell, and editor heading menu" do
        document = docs_documents(:meeting_notes)

        get tool_docs_document_path(@tool, document)
        assert_response :success
        assert_select "[data-document-toc-assign-ids-value]", count: 0
        assert_select "[data-controller='document-actions']" do
          assert_select "[role='menuitem']", text: /Copy link/
          assert_select "[role='menuitem']", text: /Copy as Markdown/
          assert_select "a[role='menuitem'][download][data-action='click->document-actions#download']", text: /Download as Markdown/
          assert_select "a[role='menuitem'][download][data-action='click->document-actions#download']", text: /Download as HTML/
          assert_select "[role='menuitem']", text: /Print/
          assert_select "[role='menuitem']", text: /Delete/
        end
        assert_select "[data-document-toc-target='rail'][hidden]"
        assert_select "[data-document-toc-target='toggle'][hidden]"

        get edit_tool_docs_document_path(@tool, document)
        assert_response :success
        assert_select "button[slot='heading-button'][data-document-editor-target='headingButton']"
        assert_select "[data-document-editor-target='headingMenu']" do
          assert_select "[data-heading-level='0']", text: /Paragraph/
          assert_select "[data-heading-level='1']", text: /Heading 1/
          assert_select "[data-heading-level='2']", text: /Heading 2/
          assert_select "[data-heading-level='3']", text: /Heading 3/
          assert_select "kbd", count: 0
        end
        assert_select "button[slot='after-ordered-list-button'][data-document-editor-target='taskListButton']"
        assert_select "button[slot='before-attach-files-button'][data-document-editor-target='insertTableButton']"
        assert_select "button[slot='before-attach-files-button'][data-document-editor-target='tableMenuButton'][hidden]"
        assert_select "[data-document-editor-target='tableMenu']" do
          assert_select "[data-table-action='addRowBefore']", text: /Add row above/
          assert_select "[data-table-action='addRowAfter']", text: /Add row below/
          assert_select "[data-table-action='deleteRow']", text: /Delete row/
          assert_select "[data-table-action='addColumnBefore']", text: /Add column before/
          assert_select "[data-table-action='addColumnAfter']", text: /Add column after/
          assert_select "[data-table-action='deleteColumn']", text: /Delete column/
          assert_select "[data-table-action='deleteTable']", text: /Delete table/
        end
        assert_select "[data-controller='document-actions']" do
          assert_select "[role='menuitem']", text: /Copy link/
          assert_select "[role='menuitem']", text: /Copy as Markdown/
          assert_select "a[role='menuitem'][download][data-action='click->document-actions#download']", text: /Download as Markdown/
          assert_select "a[role='menuitem'][download][data-action='click->document-actions#download']", text: /Download as HTML/
          assert_select "[role='menuitem']", text: /Print/
          assert_select "[role='menuitem']", text: /Delete/
        end
        assert_select "[data-document-toc-target='rail'][hidden]"
      end

      test "show renders tables and task lists with server-disabled checkboxes and strips hostile markup" do
        document = docs_documents(:meeting_notes)
        document.update!(
          title: "Checklist",
          content: '<table><tbody><tr><th colspan="2"><p>Task</p></th><th><p>State</p></th></tr><tr><td colspan="2"><p>Build</p></td><td><p>Done</p></td></tr></tbody></table><ul data-type="taskList"><li data-type="taskItem" data-checked="true"><label><input type="checkbox" checked="checked" name="evil" value="1" form="f"><span></span></label><div><p>First</p></div></li><li data-type="taskItem" data-checked="false"><label><input type="checkbox"><span></span></label><div><p>Second</p></div></li></ul><p><input type="checkbox"><input type="text" value="bad"></p><script>alert(1)</script><img src="x" onerror="alert(2)">'
        )

        get tool_docs_document_path(@tool, document)
        assert_response :success
        assert_select ".document-view table th[colspan='2']", text: "Task"
        assert_select ".document-view table td[colspan='2']", text: "Build"
        assert_select '.document-view ul[data-type="taskList"] li[data-type="taskItem"][data-checked="true"]', text: /First/
        assert_select '.document-view ul[data-type="taskList"] li[data-type="taskItem"][data-checked="false"]', text: /Second/
        assert_select '.document-view ul[data-type="taskList"] li[data-type="taskItem"] input[type="checkbox"][disabled]', count: 2
        assert_select '.document-view input[type="checkbox"]:not([disabled])', count: 0
        assert_select '.document-view input[name], .document-view input[value], .document-view input[form], .document-view input[type="text"]', count: 0
        assert_select ".document-view p input", count: 0
        assert_select ".document-view script, .document-view [onerror]", count: 0
        assert_not_includes response.body, "alert(1)"
        assert_not_includes response.body, "alert(2)"

        get tool_docs_document_path(@tool, document, format: :md)
        assert_response :success
        assert_includes response.body, "| Task |  | State |\n| --- | --- | --- |\n| Build |  | Done |"
        assert_includes response.body, "- [x] First\n- [ ] Second"

        get tool_docs_document_path(@tool, document, format: :html, download: 1)
        assert_response :success
        assert_includes response.body, "<table>"
        assert_includes response.body, 'data-type="taskList"'
        assert_not_includes response.body, "alert(1)"
        assert_not_includes response.body, "onerror"
      end
    end
  end
end
