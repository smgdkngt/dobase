# frozen_string_literal: true

require "test_helper"

module Tools
  class BoardsApiTest < ActionDispatch::IntegrationTest
    setup do
      @user = users(:one)
      @headers = api_headers(@user)
      @tool = tools(:project_board)
      @card = cards(:first_task)
    end

    test "board lists columns with their active cards" do
      cards(:second_task).update!(archived_at: Time.current)

      get tool_board_path(@tool), headers: @headers

      assert_response :success
      body = response.parsed_body
      assert_equal @tool.id, body.dig("tool", "id")
      assert_equal [ "To Do", "In Progress", "Done" ], body["columns"].map { |column| column["name"] }

      todo = body["columns"].first
      assert_equal [ "First task" ], todo["cards"].map { |card| card["title"] }
      assert_equal tool_board_url(@tool, card: @card.id), todo["cards"].first["url"]
    end

    test "board with archived=true lists only archived cards" do
      cards(:second_task).update!(archived_at: Time.current)

      get tool_board_path(@tool, archived: true), headers: @headers

      titles = response.parsed_body["columns"].flat_map { |column| column["cards"] }.map { |card| card["title"] }
      assert_equal [ "Second task" ], titles
    end

    test "board is forbidden for tools the user can't access" do
      get tool_board_path(@tool), headers: api_headers(users(:two))

      assert_response :forbidden
    end

    test "card shows description, column, comments, activities and attachments" do
      @card.update!(description: "<p>Description of first task</p>")
      @card.move_to(columns(:in_progress), by: @user)
      @card.comments.create!(user: users(:one), body: "<p>Looks <strong>good</strong></p>")

      get tool_board_card_path(@tool, @card), headers: @headers

      assert_response :success
      body = response.parsed_body
      assert_equal "Description of first task", body["description"]
      assert_equal "In Progress", body.dig("column", "name")
      assert_equal "Looks good", body["comments"].first["body"]
      assert_includes body["comments"].first["body_html"], "<strong>good</strong>"
      assert_nil body["comments"].first["edited_at"]
      assert_equal @user.email_address, body["comments"].first.dig("user", "email_address")
      assert_equal [ { "kind" => "moved", "detail" => "In Progress", "user_id" => @user.id } ],
        body["activities"].map { |a| { "kind" => a["kind"], "detail" => a["detail"], "user_id" => a.dig("user", "id") } }
      assert_equal 1, body["activities_count"]
      assert_equal [], body["attachments"]
    end

    test "card json returns only the newest 100 activities in chronological order with total count" do
      105.times { |i| @card.activities.create!(kind: "moved", detail: "Step #{i + 1}", user: @user, created_at: (200 - i).minutes.ago) }

      get tool_board_card_path(@tool, @card), headers: @headers

      assert_response :success
      body = response.parsed_body
      assert_equal 100, body["activities"].size
      assert_equal 105, body["activities_count"]
      assert_equal "Step 6", body["activities"].first["detail"]
      assert_equal "Step 105", body["activities"].last["detail"]
    end

    test "rich text HTML comes back sanitized" do
      @card.update!(description: %(<p>Hi <img src="x" onerror="alert(1)"><a href="javascript:alert(2)">link</a></p>))

      get tool_board_card_path(@tool, @card), headers: @headers

      html = response.parsed_body["description_html"]
      assert_includes html, "<p>Hi"
      assert_not_includes html, "onerror"
      assert_not_includes html, "javascript:"
    end

    test "create adds a card with all attributes and notifies the assignee" do
      user_two = users(:two)
      @tool.collaborators.create!(user: user_two, role: "collaborator")

      assert_difference -> { user_two.notifications.count }, 1 do
        post column_cards_path(columns(:todo)), headers: @headers, as: :json, params: {
          card: { title: "Ship API", description: "<p>With a CLI</p>", color: "green", due_date: "2026-10-01", assigned_user_id: user_two.id }
        }
      end

      assert_response :created
      body = response.parsed_body
      assert_equal "Ship API", body["title"]
      assert_equal "With a CLI", body["description"]
      assert_equal "green", body["color"]
      assert_equal "2026-10-01", body["due_date"]
      assert_equal user_two.id, body.dig("assignee", "id")
      assert_equal columns(:todo).cards.maximum(:position), body["position"]
    end

    test "create without a title returns errors" do
      post column_cards_path(columns(:todo)), params: { card: { title: "" } }, headers: @headers, as: :json

      assert_response :unprocessable_entity
      assert_includes response.parsed_body["errors"], "Title can't be blank"
    end

    test "update returns the card" do
      patch tool_board_card_path(@tool, @card), params: { card: { title: "Renamed", due_date: "" } }, headers: @headers, as: :json

      assert_response :success
      assert_equal "Renamed", response.parsed_body["title"]
      assert_nil response.parsed_body["due_date"]
    end

    test "update refuses an assignee who isn't on the board" do
      assert_no_difference -> { Noticed::Notification.count } do
        patch tool_board_card_path(@tool, @card), params: { card: { assigned_user_id: users(:two).id } }, headers: @headers, as: :json
      end

      assert_response :unprocessable_entity
      assert_includes response.parsed_body["errors"], "Assigned user must be a collaborator on this tool"
    end

    test "create refuses an assignee who isn't on the board" do
      assert_no_difference -> { ::Boards::Card.count } do
        post column_cards_path(columns(:todo)), params: { card: { title: "Harvest", assigned_user_id: users(:two).id } }, headers: @headers, as: :json
      end

      assert_response :unprocessable_entity
    end

    test "position moves a card to another column" do
      patch tool_board_card_position_path(@tool, @card), params: { column_id: columns(:done).id, position: 0 }, headers: @headers, as: :json

      assert_response :success
      assert_equal "Done", response.parsed_body.dig("column", "name")
      assert_equal [ "First task", "Completed task" ], columns(:done).cards.reload.map(&:title)
      assert_equal [ 0, 1 ], columns(:done).cards.map(&:position)
    end

    test "position without a position moves the card to the bottom" do
      patch tool_board_card_position_path(@tool, @card), params: { column_id: columns(:done).id }, headers: @headers, as: :json

      assert_equal [ "Completed task", "First task" ], columns(:done).cards.reload.map(&:title)
    end

    test "position reorders within the same column" do
      patch tool_board_card_position_path(@tool, cards(:second_task)), params: { position: 0 }, headers: @headers, as: :json

      assert_equal [ "Second task", "First task" ], columns(:todo).cards.reload.map(&:title)
    end

    # The board lists a column's open cards, so that is what a position counts
    test "position counts the cards the board shows, not the archived ones" do
      cards(:first_task).update!(archived_at: Time.current)
      columns(:todo).cards.create!(title: "Fourth task", position: 2)

      patch tool_board_card_position_path(@tool, cards(:third_task)), params: { column_id: columns(:todo).id, position: 1 }, headers: @headers, as: :json

      assert_response :success
      assert_equal [ "Second task", "Third task", "Fourth task" ], columns(:todo).cards.active.reload.map(&:title)
      assert_equal 1, response.parsed_body["position"]
    end

    test "position refuses a column from another board" do
      other_column = boards(:shared).columns.create!(name: "Elsewhere")

      patch tool_board_card_position_path(@tool, @card), params: { column_id: other_column.id }, headers: @headers, as: :json

      assert_response :not_found
      assert_equal columns(:todo), @card.reload.column
    end

    test "position notifies the assignee when the card changes column" do
      user_two = users(:two)
      @tool.collaborators.create!(user: user_two, role: "collaborator")
      @card.update!(assigned_user: user_two)

      assert_difference -> { user_two.notifications.count }, 1 do
        patch tool_board_card_position_path(@tool, @card), params: { column_id: columns(:done).id }, headers: @headers, as: :json
      end
    end

    test "archive and unarchive return the card" do
      post tool_board_card_archive_path(@tool, @card), headers: @headers, as: :json
      assert_response :success
      assert response.parsed_body["archived"]

      delete tool_board_card_archive_path(@tool, @card), headers: @headers, as: :json
      assert_response :success
      assert_not response.parsed_body["archived"]
    end

    test "destroy returns no content" do
      delete tool_board_card_path(@tool, @card), headers: @headers, as: :json

      assert_response :no_content
      assert_not ::Boards::Card.exists?(@card.id)
    end

    test "comments can be added, shown, edited and removed" do
      post tool_board_card_comments_path(@tool, @card), params: { body: "On it" }, headers: @headers, as: :json

      assert_response :created
      comment_id = response.parsed_body["id"]
      assert_equal "On it", response.parsed_body["body"]
      assert_nil response.parsed_body["edited_at"]

      get tool_board_card_comment_path(@tool, @card, comment_id), headers: @headers
      assert_response :success
      assert_equal "On it", response.parsed_body["body"]

      patch tool_board_card_comment_path(@tool, @card, comment_id), params: { body: "<p>Fixed <strong>typo</strong></p>" }, headers: @headers, as: :json
      assert_response :success
      assert_equal "Fixed typo", response.parsed_body["body"]
      assert_includes response.parsed_body["body_html"], "<strong>typo</strong>"
      assert_not_nil response.parsed_body["edited_at"]

      delete tool_board_card_comment_path(@tool, @card, comment_id), headers: @headers, as: :json
      assert_response :no_content
      assert_equal 0, @card.comments.count
    end

    test "editing a card comment enforces author, body presence, and write permission" do
      user_two = users(:two)
      @tool.collaborators.create!(user: user_two, role: "collaborator")
      comment = @card.comments.create!(user: @user, body: "<p>Original</p>")

      patch tool_board_card_comment_path(@tool, @card, comment), params: { body: "Hijack" }, headers: api_headers(user_two), as: :json
      assert_response :forbidden
      assert_equal "Only the author can edit this comment", response.parsed_body["error"]

      patch tool_board_card_comment_path(@tool, @card, comment), params: { body: "Nope" }, headers: api_headers(@user, permission: "read"), as: :json
      assert_response :forbidden

      patch tool_board_card_comment_path(@tool, @card, comment), params: {}, headers: @headers, as: :json
      assert_response :bad_request

      patch tool_board_card_comment_path(@tool, @card, comment), params: { body: "" }, headers: @headers, as: :json
      assert_response :unprocessable_entity
      assert_equal "Original", comment.reload.body.to_plain_text
    end

    test "a blank comment returns errors" do
      post tool_board_card_comments_path(@tool, @card), params: { body: "" }, headers: @headers, as: :json

      assert_response :unprocessable_entity
      assert response.parsed_body["errors"].any?
    end

    test "attachments can be uploaded" do
      file = Rack::Test::UploadedFile.new(StringIO.new("hello"), "text/plain", original_filename: "notes.txt")

      post tool_board_card_attachments_path(@tool, @card), params: { file: file }, headers: @headers

      assert_response :created
      assert_equal "notes.txt", response.parsed_body["filename"]
      assert response.parsed_body["download_url"].present?
    end

    test "programs can't be attached, and nothing is saved when one of the files is refused" do
      files = [
        Rack::Test::UploadedFile.new(StringIO.new("fine"), "text/plain", original_filename: "notes.txt"),
        Rack::Test::UploadedFile.new(StringIO.new("MZ"), "application/x-msdownload", original_filename: "setup.exe")
      ]
      sign_in_as @user

      assert_no_difference -> { @card.attachments.count } do
        post tool_board_card_attachments_path(@tool, @card), params: { files: files }
      end
      assert_redirected_to tool_board_card_path(@tool, @card)
      assert_equal "File type .exe is not allowed for security reasons", flash[:alert]
    end

    test "the API says why an attachment was refused" do
      file = Rack::Test::UploadedFile.new(StringIO.new("echo hi"), "application/x-sh", original_filename: "run")

      post tool_board_card_attachments_path(@tool, @card), params: { file: file }, headers: @headers

      assert_response :unprocessable_entity
      assert_equal [ "File type is not allowed for security reasons" ], response.parsed_body["errors"]
    end

    test "several files can be attached at once" do
      files = %w[one.txt two.txt].map { |name| Rack::Test::UploadedFile.new(StringIO.new(name), "text/plain", original_filename: name) }

      sign_in_as @user

      assert_difference -> { @card.attachments.count }, 2 do
        post tool_board_card_attachments_path(@tool, @card), params: { files: files }
      end

      assert_redirected_to tool_board_card_path(@tool, @card)
      assert_equal %w[one.txt two.txt], @card.attachments.order(:id).pluck(:filename)
    end

    test "columns can be created, renamed, reordered and deleted" do
      post tool_board_columns_path(@tool), params: { name: "Review" }, headers: @headers, as: :json
      assert_response :created
      column_id = response.parsed_body["id"]
      assert_equal "Review", response.parsed_body["name"]

      patch tool_board_column_path(@tool, column_id), params: { name: "QA" }, headers: @headers, as: :json
      assert_response :success
      assert_equal "QA", response.parsed_body["name"]

      ordered = [ column_id, columns(:todo).id, columns(:in_progress).id, columns(:done).id ]
      patch tool_board_positions_path(@tool), params: { column_ids: ordered }, headers: @headers, as: :json
      assert_response :success
      assert_equal ordered, response.parsed_body["columns"].pluck("id")
      assert_equal ordered, @tool.board.columns.order(:position).pluck(:id)

      delete tool_board_column_path(@tool, column_id), headers: @headers, as: :json
      assert_response :no_content
    end

    test "read-only tokens can read but not change the board" do
      headers = api_headers(@user, permission: "read")

      get tool_board_card_path(@tool, @card), headers: headers
      assert_response :success

      patch tool_board_card_path(@tool, @card), params: { card: { title: "Nope" } }, headers: headers, as: :json
      assert_response :forbidden
      assert_equal "First task", @card.reload.title

      patch tool_board_positions_path(@tool), params: { column_ids: [ columns(:done).id, columns(:todo).id ] }, headers: headers, as: :json
      assert_response :forbidden
    end

    test "cards and comments accept markdown format without returning *_markdown" do
      post column_cards_path(columns(:todo)), headers: @headers, as: :json, params: {
        card: { title: "Markdown card", description: "- Point **one**", description_format: "markdown" }
      }
      assert_response :created
      card = response.parsed_body
      assert_includes card["description_html"], "<strong>one</strong>"
      assert_not card.key?("description_markdown")

      patch tool_board_card_path(@tool, card["id"]), headers: @headers, as: :json, params: {
        card: { description: "Updated *note*", description_format: "markdown" }
      }
      assert_response :success
      assert_includes response.parsed_body["description_html"], "<em>note</em>"
      assert_not response.parsed_body.key?("description_markdown")

      post tool_board_card_comments_path(@tool, card["id"]), headers: @headers, as: :json, params: {
        body: "Ship **now**", body_format: "markdown"
      }
      assert_response :created
      assert_includes response.parsed_body["body_html"], "<strong>now</strong>"
      assert_not response.parsed_body.key?("body_markdown")
    end

    test "card descriptions and comments keep old sanitization and markdown conversion without tables or inputs" do
      hostile_html = '<table><tr><td>Cell</td></tr></table><input type="checkbox" checked><script>alert(1)</script><img src="x" onerror="alert(2)">'
      gfm = "| A | B |\n| --- | --- |\n| 1 | 2 |\n\n- [ ] Check"

      post column_cards_path(columns(:todo)), headers: @headers, as: :json, params: {
        card: { title: "HTML Card", description: hostile_html }
      }
      assert_response :created
      card = response.parsed_body
      [ card["description_html"], ::Boards::Card.find(card["id"]).description.to_s ].each do |output|
        assert_not_includes output, "<table"
        assert_not_includes output, "<input"
        assert_not_includes output, "<script"
        assert_not_includes output, "onerror"
      end

      patch tool_board_card_path(@tool, card["id"]), headers: @headers, as: :json, params: {
        card: { description: gfm, description_format: "markdown" }
      }
      assert_response :success
      assert_not_includes response.parsed_body["description_html"], "<table"
      assert_not_includes response.parsed_body["description_html"], "<input"
      assert_not_includes response.parsed_body["description_html"], 'data-type="taskList"'

      post tool_board_card_comments_path(@tool, card["id"]), headers: @headers, as: :json, params: {
        body: hostile_html
      }
      assert_response :created
      [ response.parsed_body["body_html"], ::Boards::Comment.find(response.parsed_body["id"]).body.to_s ].each do |output|
        assert_not_includes output, "<table"
        assert_not_includes output, "<input"
        assert_not_includes output, "<script"
        assert_not_includes output, "onerror"
      end

      post tool_board_card_comments_path(@tool, card["id"]), headers: @headers, as: :json, params: {
        body: gfm, body_format: "markdown"
      }
      assert_response :created
      assert_not_includes response.parsed_body["body_html"], "<table"
      assert_not_includes response.parsed_body["body_html"], "<input"
      assert_not_includes response.parsed_body["body_html"], 'data-type="taskList"'
    end
  end
end
