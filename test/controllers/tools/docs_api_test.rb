# frozen_string_literal: true

require "test_helper"

module Tools
  class DocsApiTest < ActionDispatch::IntegrationTest
    include ActionCable::TestHelper

    setup do
      @user = users(:one)
      @other_user = users(:two)
      @headers = api_headers(@user)
      @tool = tools(:my_docs)
      @tool.collaborators.create!(user: @other_user, role: "collaborator")
      @document = docs_documents(:meeting_notes)
    end

    test "docs lists documents with a preview, word count and who edited them" do
      # (edited after everything in the fixtures, whose times are the second they were
      # loaded in: two of them a second apart put another document first)
      @document.update!(content: "<p>Agenda: ship the <strong>API</strong> today</p>", updated_by: @other_user, last_edited_at: 1.minute.from_now)

      get tool_docs_path(@tool), headers: @headers

      assert_response :success
      body = response.parsed_body
      assert_equal @tool.id, body.dig("tool", "id")
      assert_equal tool_docs_url(@tool), body["url"]
      assert_equal [ "Meeting Notes", "Empty Document", "Project Plan" ], body["documents"].map { |document| document["title"] }
      assert_equal 1, body["page"]
      assert_equal 1, body["total_pages"]
      assert_equal 3, body["total_count"]
      assert_not body.key?("query")

      document = body["documents"].first
      assert_equal "Agenda: ship the API today", document["preview"]
      assert_equal 5, document["word_count"]
      assert_equal @other_user.email_address, document.dig("updated_by", "email_address")
      assert_equal false, document["locked"]
      assert_nil document["locked_by"]
      assert_equal tool_docs_document_url(@tool, @document), document["url"]
      assert_not document.key?("content")
    end

    test "docs shows who is editing while the lock is live" do
      @document.update_columns(locked_by_id: @other_user.id, locked_at: 1.minute.ago)
      docs_documents(:project_plan).update_columns(locked_by_id: @other_user.id, locked_at: 10.minutes.ago)

      get tool_docs_path(@tool), headers: @headers

      documents = response.parsed_body["documents"].index_by { |document| document["title"] }
      assert documents["Meeting Notes"]["locked"]
      assert_equal @other_user.name, documents.dig("Meeting Notes", "locked_by", "name")
      assert_not documents["Project Plan"]["locked"]
      assert_nil documents["Project Plan"]["locked_by"]
    end

    test "docs paginates 30 per page and filters by q" do
      32.times do |index|
        @tool.documents.create!(
          title: format("Call Note %02d", index),
          content: "<p>#{index.even? ? 'Alpha' : 'Beta'} discussion #{index}</p>",
          last_edited_at: index.minutes.ago
        )
      end

      get tool_docs_path(@tool), headers: @headers
      assert_response :success
      body = response.parsed_body
      assert_equal 1, body["page"]
      assert_equal 2, body["total_pages"]
      assert_equal 35, body["total_count"]
      assert_equal 30, body["documents"].size

      get tool_docs_path(@tool, page: 2), headers: @headers
      assert_response :success
      body = response.parsed_body
      assert_equal 2, body["page"]
      assert_equal 5, body["documents"].size

      get tool_docs_path(@tool, q: "alpha"), headers: @headers
      assert_response :success
      body = response.parsed_body
      assert_equal "alpha", body["query"]
      assert_equal 16, body["total_count"]
      assert_equal 1, body["total_pages"]
      assert_equal 16, body["documents"].size
    end

    test "docs doesn't remember a view mode for JSON requests" do
      get tool_docs_path(@tool, view: "list"), headers: @headers

      assert_response :success
      assert_nil response.cookies["docs_view"]
    end

    test "docs is forbidden for tools the user can't access" do
      get tool_docs_path(@tool), headers: api_headers(users(:with_otp))

      assert_response :forbidden
    end

    test "document shows its content as text and HTML" do
      @document.update!(content: "<h1>Notes</h1><p>Hello <em>team</em></p>")

      get tool_docs_document_path(@tool, @document), headers: @headers

      assert_response :success
      body = response.parsed_body
      assert_equal "Meeting Notes", body["title"]
      assert_includes body["content"], "Hello team"
      assert_includes body["content_html"], "<em>team</em>"
      assert_equal @user.email_address, body.dig("creator", "email_address")
    end

    test "reading a document through the API leaves its notifications unread" do
      DocumentCreatedNotifier.with(document: @document, creator: @other_user, tool: @tool).deliver(@user)

      assert_no_difference -> { @user.notifications.unread.count } do
        get tool_docs_document_path(@tool, @document), headers: @headers
      end

      assert_response :success
    end

    test "opening a document in the browser reads its notifications" do
      DocumentCreatedNotifier.with(document: @document, creator: @other_user, tool: @tool).deliver(@user)
      sign_in_as @user

      assert_difference -> { @user.notifications.unread.count }, -1 do
        get tool_docs_document_path(@tool, @document)
      end
    end

    test "plain-text content keeps headings on their own line" do
      @document.update!(content: "<h2>Brand voice</h2><p>Fun and adventurous</p>")

      get tool_docs_document_path(@tool, @document), headers: @headers

      assert_equal "Brand voice\n\nFun and adventurous", response.parsed_body["content"]
    end

    test "document from another docs tool is not found" do
      other_tool = Tool.create!(name: "Other Docs", owner: @user, tool_type: tool_types(:docs))

      get tool_docs_document_path(other_tool, @document), headers: @headers
      assert_response :not_found

      patch tool_docs_document_path(other_tool, @document), params: { docs_document: { title: "Moved" } }, headers: @headers, as: :json
      assert_response :not_found
      assert_equal "Meeting Notes", @document.reload.title
    end

    test "create makes a document with a title and content and notifies collaborators" do
      assert_difference -> { @other_user.notifications.count }, 1 do
        post tool_docs_documents_path(@tool), headers: @headers, as: :json, params: {
          docs_document: { title: "Launch plan", content: "<p>Step <strong>one</strong></p>" }
        }
      end

      assert_response :created
      body = response.parsed_body
      assert_equal "Launch plan", body["title"]
      assert_equal "Step one", body["content"]
      assert_includes body["content_html"], "<strong>one</strong>"
      assert_equal @user.id, body.dig("creator", "id")

      document = ::Docs::Document.find(body["id"])
      assert_equal @tool, document.tool
      assert_nil document.locked_by
    end

    test "create without attributes makes an untitled document" do
      post tool_docs_documents_path(@tool), params: { docs_document: { content: "<p>Draft</p>" } }, headers: @headers, as: :json

      assert_response :created
      assert_equal "Untitled", response.parsed_body["title"]
    end

    test "create with a blank title returns errors" do
      assert_no_difference -> { ::Docs::Document.count } do
        post tool_docs_documents_path(@tool), params: { docs_document: { title: "" } }, headers: @headers, as: :json
      end

      assert_response :unprocessable_entity
      assert_includes response.parsed_body["errors"], "Title can't be blank"
    end

    test "update changes the title and content and broadcasts the change" do
      assert_broadcasts DocumentChannel.broadcasting_for(@document), 1 do
        patch tool_docs_document_path(@tool, @document), headers: @headers, as: :json, params: {
          docs_document: { title: "Weekly notes", content: "<p>Updated</p>" }
        }
      end

      assert_response :success
      assert_equal "Weekly notes", response.parsed_body["title"]
      assert_equal "Updated", response.parsed_body["content"]
      assert_equal "Updated", @document.reload.content.to_plain_text
      assert_equal @user, @document.updated_by
    end

    test "update throws away the copy the editors shared and tells the ones still open" do
      @document.updates.create!(data: "\x01")

      assert_broadcast_on(DocumentSyncChannel.broadcasting_for(@document), type: "replaced", generation: 1) do
        patch tool_docs_document_path(@tool, @document), params: { docs_document: { content: "<p>From outside</p>" } }, headers: @headers, as: :json
      end

      assert_response :success
      assert_empty @document.updates.reload
    end

    test "a save that leaves the content out keeps it" do
      @document.update!(content: "<p>Still here</p>")
      sign_in_as @user

      patch tool_docs_document_path(@tool, @document),
        params: { docs_document: { title: "Renamed" } }, headers: { "Accept" => "application/json" }

      assert_response :success
      assert_equal "Renamed", @document.reload.title
      assert_equal "Still here", @document.content.to_plain_text
    end

    test "update with a blank title returns errors" do
      patch tool_docs_document_path(@tool, @document), params: { docs_document: { title: "" } }, headers: @headers, as: :json

      assert_response :unprocessable_entity
      assert_includes response.parsed_body["errors"], "Title can't be blank"
    end

    test "update is refused while someone else is editing" do
      @document.update_columns(locked_by_id: @other_user.id, locked_at: 1.minute.ago)

      patch tool_docs_document_path(@tool, @document), params: { docs_document: { content: "<p>Overwrite</p>" } }, headers: @headers, as: :json

      assert_response :conflict
      assert_equal "User Two is editing this document", response.parsed_body["error"]
      assert_equal "", @document.reload.content.to_plain_text
    end

    test "destroy is refused while someone else is editing" do
      @document.update_columns(locked_by_id: @other_user.id, locked_at: 1.minute.ago)

      delete tool_docs_document_path(@tool, @document), headers: @headers, as: :json

      assert_response :conflict
      assert ::Docs::Document.exists?(@document.id)
    end

    test "update goes through once the other editor's lock has expired" do
      @document.update_columns(locked_by_id: @other_user.id, locked_at: 10.minutes.ago)

      patch tool_docs_document_path(@tool, @document), params: { docs_document: { content: "<p>Mine now</p>" } }, headers: @headers, as: :json

      assert_response :success
      assert_equal "Mine now", @document.reload.content.to_plain_text
    end

    test "the lock holder can still save through the API" do
      @document.update_columns(locked_by_id: @user.id, locked_at: 1.minute.ago)

      patch tool_docs_document_path(@tool, @document), params: { docs_document: { content: "<p>Still mine</p>" } }, headers: @headers, as: :json

      assert_response :success
      assert_equal "Still mine", @document.reload.content.to_plain_text
    end

    test "the editor's autosave keeps working while someone else is writing too" do
      @document.update_columns(locked_by_id: @user.id, locked_at: 1.minute.ago)
      sign_in_as @other_user
      get edit_tool_docs_document_path(@tool, @document)
      assert_response :success

      patch tool_docs_document_path(@tool, @document),
        params: { docs_document: { title: "Autosaved", content: "<p>Typing</p>" } },
        headers: { "Accept" => "application/json" }

      assert_response :success
      assert_equal "Autosaved", @document.reload.title
      assert_equal "Typing", @document.content.to_plain_text
    end

    test "destroy moves document to trash and returns no content" do
      delete tool_docs_document_path(@tool, @document), headers: @headers, as: :json

      assert_response :no_content
      assert @document.reload.trashed?
      assert_not ::Docs::Document.active.exists?(@document.id)
    end

    test "trash lists trashed documents and restoration restores one" do
      @document.trash!

      get tool_docs_trash_path(@tool), headers: @headers
      assert_response :success
      assert_equal [ @document.id ], response.parsed_body["documents"].pluck("id")
      assert response.parsed_body["documents"].first["trashed_at"].present?

      post tool_docs_document_restoration_path(@tool, @document), headers: @headers, as: :json
      assert_response :success
      assert_equal @document.id, response.parsed_body["id"]
      assert_not @document.reload.trashed?
    end

    test "tokens cannot permanently delete or empty docs trash" do
      @document.trash!

      delete tool_docs_document_purge_path(@tool, @document), headers: @headers, as: :json
      assert_response :forbidden
      assert ::Docs::Document.exists?(@document.id)

      delete tool_docs_trash_path(@tool), headers: @headers, as: :json
      assert_response :forbidden
      assert ::Docs::Document.exists?(@document.id)
    end

    test "tokens can't open the editor or take the lock" do
      get edit_tool_docs_document_path(@tool, @document), headers: @headers

      assert_response :forbidden
      assert_nil @document.reload.locked_by_id
    end

    test "read-only tokens can read documents but not change them" do
      headers = api_headers(@user, permission: "read")

      get tool_docs_path(@tool), headers: headers
      assert_response :success

      get tool_docs_document_path(@tool, @document), headers: headers
      assert_response :success

      assert_no_difference -> { ::Docs::Document.count } do
        post tool_docs_documents_path(@tool), params: { docs_document: { title: "Nope" } }, headers: headers, as: :json
      end
      assert_response :forbidden

      patch tool_docs_document_path(@tool, @document), params: { docs_document: { title: "Nope" } }, headers: headers, as: :json
      assert_response :forbidden

      delete tool_docs_document_path(@tool, @document), headers: headers, as: :json
      assert_response :forbidden
      assert_equal "Meeting Notes", @document.reload.title
    end

    test "document show includes content_markdown" do
      @document.update!(content: "<h1>Notes</h1><p>Hello <strong>team</strong></p><ul><li>Ship</li></ul>")

      get tool_docs_document_path(@tool, @document), headers: @headers

      assert_response :success
      assert_equal "# Notes\n\nHello **team**\n\n- Ship", response.parsed_body["content_markdown"]
    end

    test "read-only tokens can fetch document exports as markdown and standalone html" do
      @document.update!(content: "<h2>Plan</h2><p>Ship <strong>now</strong></p>")
      read_headers = api_headers(@user, permission: "read")

      get tool_docs_document_path(@tool, @document, format: :md), headers: read_headers
      assert_response :success
      assert_equal "text/markdown", response.media_type
      assert_equal "# Meeting Notes\n\n## Plan\n\nShip **now**\n", response.body

      get tool_docs_document_path(@tool, @document, format: :html, download: 1), headers: read_headers
      assert_response :success
      assert_equal "text/html", response.media_type
      assert_includes response.headers["Content-Disposition"], "attachment"
      assert_includes response.body, "<h2>Plan</h2>"

      get tool_docs_document_path(@tool, @document, format: :md), headers: api_headers(users(:with_otp))
      assert_response :forbidden
    end

    test "create and update convert markdown to editor HTML" do
      post tool_docs_documents_path(@tool), headers: @headers, as: :json, params: {
        docs_document: { title: "Spec", content: "# Spec\n\n- Item **one**", content_format: "markdown" }
      }

      assert_response :created
      body = response.parsed_body
      assert_includes body["content_html"], "<h1>Spec</h1>"
      assert_includes body["content_html"], "<strong>one</strong>"
      assert_equal "# Spec\n\n- Item **one**", body["content_markdown"]

      document = ::Docs::Document.find(body["id"])
      patch tool_docs_document_path(@tool, document), headers: @headers, as: :json, params: {
        docs_document: { content: "## Updated\n\nDone *now*", content_format: "markdown" }
      }

      assert_response :success
      assert_includes response.parsed_body["content_html"], "<h2>Updated</h2>"
      assert_includes response.parsed_body["content_html"], "<em>now</em>"
    end

    test "create and show preserve GFM tables and task lists via markdown format" do
      md = <<~MD.strip
        | Name | Role |
        | --- | --- |
        | Alice | Dev |

        - [ ] Review PR
        - [x] Deploy
      MD

      post tool_docs_documents_path(@tool), headers: @headers, as: :json, params: {
        docs_document: { title: "Release", content: md, content_format: "markdown" }
      }

      assert_response :created
      body = response.parsed_body
      assert_includes body["content_html"], "<table>"
      assert_includes body["content_html"], "<th>Name</th>"
      assert_includes body["content_html"], 'data-type="taskList"'
      assert_includes body["content_html"], 'data-checked="true"'
      assert_equal md, body["content_markdown"]
    end

    test "create rejects an unknown content_format" do
      post tool_docs_documents_path(@tool), headers: @headers, as: :json, params: {
        docs_document: { title: "Bad", content: "Hi", content_format: "rst" }
      }

      assert_response :unprocessable_entity
      assert_includes response.parsed_body["error"], "Invalid format"
    end

    test "update enforces if_updated_at when given" do
      @document.update!(content: "<p>v1</p>")
      original_timestamp = @document.updated_at.as_json

      patch tool_docs_document_path(@tool, @document), headers: @headers, as: :json, params: {
        docs_document: { content: "<p>v2</p>" },
        if_updated_at: original_timestamp
      }
      assert_response :success
      assert_equal "v2", @document.reload.content.to_plain_text

      patch tool_docs_document_path(@tool, @document), headers: @headers, as: :json, params: {
        docs_document: { content: "<p>v3</p>" },
        if_updated_at: (Time.iso8601(original_timestamp) - 5.seconds).iso8601(3)
      }
      assert_response :conflict
      assert_equal "Document was updated since then", response.parsed_body["error"]
      assert_equal @document.reload.updated_at.as_json, response.parsed_body["updated_at"]
      assert_equal "v2", @document.content.to_plain_text

      patch tool_docs_document_path(@tool, @document), headers: @headers, as: :json, params: {
        docs_document: { content: "<p>v4</p>" },
        if_updated_at: "not-a-timestamp"
      }
      assert_response :unprocessable_entity
    end

    test "append adds markdown or html content, broadcasts and resets shared copy" do
      @document.update!(content: "<h1>Minutes</h1>")
      @document.updates.create!(data: "\x01")
      ts = @document.updated_at.as_json

      assert_broadcasts DocumentChannel.broadcasting_for(@document), 1 do
        assert_broadcast_on(DocumentSyncChannel.broadcasting_for(@document), type: "replaced", generation: 1) do
          post tool_docs_document_append_path(@tool, @document), headers: @headers, as: :json, params: {
            content: "- Action **item**",
            content_format: "markdown",
            if_updated_at: ts
          }
        end
      end

      assert_response :success
      assert_includes response.parsed_body["content_html"], "<h1>Minutes</h1>"
      assert_includes response.parsed_body["content_html"], "<strong>item</strong>"
      assert_equal "# Minutes\n\n- Action **item**", response.parsed_body["content_markdown"]
      assert_empty @document.updates.reload
    end

    test "append rejects blank content, stale if_updated_at, locked documents and read-only tokens" do
      @document.update!(content: "<p>Initial</p>")

      post tool_docs_document_append_path(@tool, @document), headers: @headers, as: :json, params: { content: "  " }
      assert_response :unprocessable_entity

      post tool_docs_document_append_path(@tool, @document), headers: @headers, as: :json, params: {
        content: "<p>More</p>",
        if_updated_at: (@document.updated_at - 10.seconds).as_json
      }
      assert_response :conflict

      @document.update_columns(locked_by_id: @other_user.id, locked_at: 1.minute.ago)
      post tool_docs_document_append_path(@tool, @document), headers: @headers, as: :json, params: { content: "<p>More</p>" }
      assert_response :conflict
      assert_equal "User Two is editing this document", response.parsed_body["error"]

      post tool_docs_document_append_path(@tool, @document), headers: api_headers(@user, permission: "read"), as: :json, params: { content: "<p>More</p>" }
      assert_response :forbidden
    end

    test "replacement defaults to text, supports inline markdown, rejects html, and preserves attachments and tables" do
      blob = ActiveStorage::Blob.create_and_upload!(io: StringIO.new("hello"), filename: "spec.pdf", content_type: "application/pdf")
      attachment_html = ActionText::Attachment.from_attachable(blob).to_html
      @document.update!(content: "<h1>Notes</h1><p>Status: draft</p><table><thead><tr><th>Item</th></tr></thead><tbody><tr><td>pending</td></tr></tbody></table><p>#{attachment_html}</p>")
      @document.updates.create!(data: "\x01")
      ts = @document.reload.updated_at.as_json

      assert_broadcasts DocumentChannel.broadcasting_for(@document), 1 do
        assert_broadcast_on(DocumentSyncChannel.broadcasting_for(@document), type: "replaced", generation: 1) do
          post tool_docs_document_replacement_path(@tool, @document), headers: @headers, as: :json, params: {
            replace: "draft",
            with: "**final**",
            content_format: "markdown",
            if_updated_at: ts
          }
        end
      end

      assert_response :success
      assert_includes response.parsed_body["content_html"], "<p>Status: <strong>final</strong></p>"
      assert_empty @document.updates.reload
      stored_html = @document.reload.content.body.to_html
      assert_includes stored_html, attachment_html
      assert_includes stored_html, "<table><thead><tr><th>Item</th></tr></thead><tbody><tr><td>pending</td></tr></tbody></table>"

      # Default content_format is text (no format param)
      post tool_docs_document_replacement_path(@tool, @document), headers: @headers, as: :json, params: {
        replace: "final",
        with: "shipped"
      }
      assert_response :success
      assert_includes response.parsed_body["content_html"], "<strong>shipped</strong>"

      # Empty replacement removes matched text
      post tool_docs_document_replacement_path(@tool, @document), headers: @headers, as: :json, params: {
        replace: "shipped",
        with: ""
      }
      assert_response :success
      assert_not_includes response.parsed_body["content_html"], "shipped"

      # HTML mode is rejected
      post tool_docs_document_replacement_path(@tool, @document), headers: @headers, as: :json, params: {
        replace: "Notes",
        with: "Updated",
        content_format: "html"
      }
      assert_response :unprocessable_entity
      assert_includes response.parsed_body["error"], "Invalid format"
    ensure
      blob&.purge
    end

    test "replacement rejects passages spanning formatting boundaries, missing, ambiguous, locked, stale and read-only requests" do
      @document.update!(content: "<p>Status: <strong>draft</strong></p><p>repeat and repeat</p>")

      post tool_docs_document_replacement_path(@tool, @document), headers: @headers, as: :json, params: {
        replace: "Status: draft", with: "Status: final"
      }
      assert_response :unprocessable_entity
      assert_includes response.parsed_body["error"], "formatting boundaries"

      post tool_docs_document_replacement_path(@tool, @document), headers: @headers, as: :json, params: {
        replace: "missing", with: "x", content_format: "text"
      }
      assert_response :unprocessable_entity
      assert_includes response.parsed_body["error"], "not found"

      post tool_docs_document_replacement_path(@tool, @document), headers: @headers, as: :json, params: {
        replace: "repeat", with: "once", content_format: "text"
      }
      assert_response :unprocessable_entity
      assert_includes response.parsed_body["error"], "2 times"

      post tool_docs_document_replacement_path(@tool, @document), headers: @headers, as: :json, params: {
        replace: "and"
      }
      assert_response :unprocessable_entity

      post tool_docs_document_replacement_path(@tool, @document), headers: @headers, as: :json, params: {
        replace: "and", with: "or", content_format: "text", if_updated_at: (@document.updated_at - 10.seconds).as_json
      }
      assert_response :conflict

      @document.update_columns(locked_by_id: @other_user.id, locked_at: 1.minute.ago)
      post tool_docs_document_replacement_path(@tool, @document), headers: @headers, as: :json, params: {
        replace: "and", with: "or", content_format: "text"
      }
      assert_response :conflict

      post tool_docs_document_replacement_path(@tool, @document), headers: api_headers(@user, permission: "read"), as: :json, params: {
        replace: "and", with: "or", content_format: "text"
      }
      assert_response :forbidden
    end

    test "session requests to append and replacement check the lock and reset shared copy" do
      @document.update!(content: "<p>Initial text</p>")
      sign_in_as @user

      @document.update_columns(locked_by_id: @other_user.id, locked_at: 1.minute.ago)
      post tool_docs_document_append_path(@tool, @document), params: { content: "<p>Blocked</p>" }, as: :json
      assert_response :conflict
      assert_equal "User Two is editing this document", response.parsed_body["error"]

      post tool_docs_document_replacement_path(@tool, @document), params: { replace: "Initial", with: "Blocked" }, as: :json
      assert_response :conflict
      assert_equal "User Two is editing this document", response.parsed_body["error"]

      @document.update_columns(locked_by_id: nil, locked_at: nil)
      @document.updates.create!(data: "\x01")
      assert_broadcast_on(DocumentSyncChannel.broadcasting_for(@document), type: "replaced", generation: 1) do
        post tool_docs_document_append_path(@tool, @document), params: { content: "<p>Added</p>" }, as: :json
      end
      assert_response :success
      assert_empty @document.updates.reload

      @document.updates.create!(data: "\x02")
      assert_broadcast_on(DocumentSyncChannel.broadcasting_for(@document), type: "replaced", generation: 2) do
        post tool_docs_document_replacement_path(@tool, @document), params: { replace: "Initial", with: "Updated" }, as: :json
      end
      assert_response :success
      assert_empty @document.updates.reload
      assert_includes @document.reload.content.to_plain_text, "Updated text"
    end
  end
end
