# frozen_string_literal: true

require "test_helper"

module Tools
  module Boards
    module Cards
      class CommentsControllerTest < ActionDispatch::IntegrationTest
        setup do
          @tool = tools(:project_board)
          @card = cards(:first_task)
          @user = users(:one)
          @other = users(:two)
          @tool.collaborators.find_or_create_by!(user: @other, role: "collaborator")
        end

        test "show renders comment body frame and edited indicator when edited" do
          sign_in_as @user
          comment = @card.comments.create!(user: @user, body: "<p>Original</p>")

          get tool_board_card_comment_path(@tool, @card, comment)
          assert_response :success
          assert_select "turbo-frame#body_boards_comment_#{comment.id}"
          assert_select "[data-comment-edited]", false

          comment.update!(edited_at: Time.current)
          get tool_board_card_comment_path(@tool, @card, comment)
          assert_response :success
          assert_select "[data-comment-edited]", text: "edited"
        end

        test "edit renders form for author and forbids others including tool owners" do
          own_comment = @card.comments.create!(user: @other, body: "<p>Theirs</p>")

          sign_in_as @other
          get edit_tool_board_card_comment_path(@tool, @card, own_comment)
          assert_response :success
          assert_select "turbo-frame#body_boards_comment_#{own_comment.id} form[action=?]",
            tool_board_card_comment_path(@tool, @card, own_comment)

          sign_in_as @user
          get edit_tool_board_card_comment_path(@tool, @card, own_comment)
          assert_response :forbidden
        end

        test "update edits author comment, sets edited_at, and renders body frame" do
          sign_in_as @user
          comment = @card.comments.create!(user: @user, body: "<p>Typo</p>")

          patch tool_board_card_comment_path(@tool, @card, comment), params: { body: "<p>Fixed</p>" }

          assert_response :success
          assert_select "turbo-frame#body_boards_comment_#{comment.id}"
          assert_includes response.body, "Fixed"
          assert_select "[data-comment-edited]", text: "edited"
          assert_equal "Fixed", comment.reload.body.to_plain_text
          assert_predicate comment.edited_at, :present?
        end

        test "update with blank body returns unprocessable entity and re-renders form" do
          sign_in_as @user
          comment = @card.comments.create!(user: @user, body: "<p>Keep me</p>")

          patch tool_board_card_comment_path(@tool, @card, comment), params: { body: "" }

          assert_response :unprocessable_entity
          assert_select "turbo-frame#body_boards_comment_#{comment.id} form"
          assert_equal "Keep me", comment.reload.body.to_plain_text
          assert_nil comment.edited_at
        end

        test "update forbids editing another user's comment" do
          comment = @card.comments.create!(user: @other, body: "<p>Theirs</p>")
          sign_in_as @user

          patch tool_board_card_comment_path(@tool, @card, comment), params: { body: "<p>Hijacked</p>" }

          assert_response :forbidden
          assert_equal "Theirs", comment.reload.body.to_plain_text
        end

        test "card detail shows edit option only for author and interleaves activities" do
          sign_in_as @user
          own = @card.comments.create!(user: @user, body: "<p>First comment</p>", created_at: 3.days.ago)
          @card.activities.create!(kind: "moved", detail: "In Progress", user: @other, created_at: 2.days.ago)
          theirs = @card.comments.create!(user: @other, body: "<p>Second comment</p>", created_at: 1.day.ago)

          get tool_board_card_path(@tool, @card)

          assert_response :success
          assert_includes response.body, edit_tool_board_card_comment_path(@tool, @card, own)
          assert_not_includes response.body, edit_tool_board_card_comment_path(@tool, @card, theirs)
          assert_select "[data-card-activity]", count: 1
          assert_operator response.body.index("First comment"), :<, response.body.index("moved this to")
          assert_operator response.body.index("moved this to"), :<, response.body.index("Second comment")
        end

        test "update does not set edited_at when body is unchanged" do
          sign_in_as @user
          comment = @card.comments.create!(user: @user, body: "<p>Unchanged</p>")

          patch tool_board_card_comment_path(@tool, @card, comment), params: { body: "<p>Unchanged</p><p></p>" }

          assert_response :success
          assert_nil comment.reload.edited_at
          assert_select "[data-comment-edited]", false
        end

        test "update notifies only newly mentioned collaborators" do
          third = User.create!(first_name: "Third", last_name: "User", email_address: "third-board@example.com", password: "password123")
          @tool.collaborators.create!(user: third, role: "collaborator")
          sign_in_as @user

          comment = @card.comments.create!(
            user: @user,
            body: %(<p>Hi <span data-id="#{@other.id}" class="mention">@#{@other.name}</span></p>)
          )
          @other.notifications.delete_all
          third.notifications.delete_all

          patch tool_board_card_comment_path(@tool, @card, comment),
            params: { body: %(<p>Hi <span data-id="#{@other.id}" class="mention">@#{@other.name}</span> and <span data-id="#{third.id}" class="mention">@#{third.name}</span></p>) }

          assert_response :success
          assert_equal 0, @other.notifications.count
          assert_equal 1, third.notifications.count
          assert_kind_of MentionNotifier, third.notifications.reload.last.event
        end

        test "forbid responds with 403 for turbo_stream and 403 json for json" do
          comment = @card.comments.create!(user: @other, body: "<p>Theirs</p>")
          sign_in_as @user

          patch tool_board_card_comment_path(@tool, @card, comment), params: { body: "<p>Nope</p>" }, as: :turbo_stream
          assert_response :forbidden

          patch tool_board_card_comment_path(@tool, @card, comment), params: { body: "<p>Nope</p>" }, as: :json
          assert_response :forbidden
          assert_equal "Only the author can edit this comment", response.parsed_body["error"]
        end

        test "card detail folds by all entries including history lines and limits activities to newest 100" do
          sign_in_as @user
          4.times { |i| @card.activities.create!(kind: "moved", detail: "Col #{i}", user: @user, created_at: (10 - i).days.ago) }
          3.times { |i| @card.comments.create!(user: @user, body: "<p>Remark #{i}</p>", created_at: (5 - i).days.ago) }

          get tool_board_card_path(@tool, @card)
          assert_response :success
          assert_select "details.comments-earlier summary .comments-earlier-show", text: "Show 2 earlier"
          assert_select "details.comments-earlier summary .comments-earlier-hide", text: "Hide earlier"
          assert_select "details.comments-earlier [data-card-activity]", count: 2
          assert_select "[data-card-activities-limit]", count: 0

          101.times { |i| @card.activities.create!(kind: "moved", detail: "Extra #{i}", user: @user, created_at: (105 - i).minutes.ago) }

          get tool_board_card_path(@tool, @card)
          assert_response :success
          assert_select "[data-card-activity]", count: ::Boards::Activity::LIMIT
          assert_select "[data-card-activities-limit]", text: /Showing the newest 100 of 105 history entries/
        end
      end
    end
  end
end
