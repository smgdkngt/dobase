# frozen_string_literal: true

require "test_helper"

module Tools
  module Todos
    module Items
      class CommentsControllerTest < ActionDispatch::IntegrationTest
        setup do
          @tool = tools(:my_todos)
          @item = todo_items(:pending_one)
          @collaborator = Collaborator.create!(tool: @tool, user: users(:two), role: "collaborator")
        end

        test "create adds a comment" do
          sign_in_as users(:one)

          assert_difference "::Todos::Comment.count", 1 do
            post tool_todo_item_comments_path(@tool, @item), params: { body: "<p>Hello</p>" }, as: :json
          end

          assert_response :created
        end

        test "the item page offers a delete control for your own comment" do
          sign_in_as users(:one)
          comment = todo_comments(:first_comment)

          get tool_todo_item_path(@tool, @item)

          assert_select "a[href=?][data-turbo-method=delete]", tool_todo_item_comment_path(@tool, @item, comment)
        end

        test "an owner can delete somebody else's comment from the page" do
          sign_in_as users(:one)
          comment = @item.comments.create!(user: users(:two), body: "<p>Theirs</p>")

          get tool_todo_item_path(@tool, @item)

          assert_select "a[href=?][data-turbo-method=delete]", tool_todo_item_comment_path(@tool, @item, comment)
        end

        test "a collaborator gets no delete control on somebody else's comment" do
          sign_in_as users(:two)
          comment = todo_comments(:first_comment)

          get tool_todo_item_path(@tool, @item)

          assert_select "a[href=?]", tool_todo_item_comment_path(@tool, @item, comment), count: 0
        end

        test "destroy removes your own comment" do
          sign_in_as users(:one)
          comment = todo_comments(:first_comment)

          assert_difference "::Todos::Comment.count", -1 do
            delete tool_todo_item_comment_path(@tool, @item, comment), as: :json
          end

          assert_response :no_content
        end

        test "destroy refuses somebody else's comment" do
          sign_in_as users(:two)
          comment = todo_comments(:first_comment)

          assert_no_difference "::Todos::Comment.count" do
            delete tool_todo_item_comment_path(@tool, @item, comment), as: :json
          end

          assert_response :forbidden
        end

        test "show renders comment body frame and edited indicator" do
          sign_in_as users(:one)
          comment = @item.comments.create!(user: users(:one), body: "<p>Original</p>")

          get tool_todo_item_comment_path(@tool, @item, comment)
          assert_response :success
          assert_select "turbo-frame#body_todos_comment_#{comment.id}"
          assert_select "[data-comment-edited]", false

          comment.update!(edited_at: Time.current)
          get tool_todo_item_comment_path(@tool, @item, comment)
          assert_response :success
          assert_select "[data-comment-edited]", text: "edited"
        end

        test "edit renders form for author and forbids owner editing another user's comment" do
          comment = @item.comments.create!(user: users(:two), body: "<p>Theirs</p>")

          sign_in_as users(:two)
          get edit_tool_todo_item_comment_path(@tool, @item, comment)
          assert_response :success
          assert_select "turbo-frame#body_todos_comment_#{comment.id} form[action=?]",
            tool_todo_item_comment_path(@tool, @item, comment)

          sign_in_as users(:one)
          get edit_tool_todo_item_comment_path(@tool, @item, comment)
          assert_response :forbidden
        end

        test "update edits author comment and rejects blank body or other users" do
          sign_in_as users(:one)
          comment = todo_comments(:first_comment)

          patch tool_todo_item_comment_path(@tool, @item, comment), params: { body: "<p>Revised</p>" }
          assert_response :success
          assert_includes response.body, "Revised"
          assert_select "[data-comment-edited]", text: "edited"
          assert_predicate comment.reload.edited_at, :present?

          patch tool_todo_item_comment_path(@tool, @item, comment), params: { body: "" }
          assert_response :unprocessable_entity
          assert_equal "Revised", comment.reload.body.to_plain_text

          sign_in_as users(:two)
          patch tool_todo_item_comment_path(@tool, @item, comment), params: { body: "<p>No</p>" }
          assert_response :forbidden
        end

        test "item page offers edit only for your own comment" do
          sign_in_as users(:one)
          own = todo_comments(:first_comment)
          theirs = @item.comments.create!(user: users(:two), body: "<p>Theirs</p>")

          get tool_todo_item_path(@tool, @item)

          assert_includes response.body, edit_tool_todo_item_comment_path(@tool, @item, own)
          assert_not_includes response.body, edit_tool_todo_item_comment_path(@tool, @item, theirs)
        end

        test "update does not set edited_at when body is unchanged" do
          sign_in_as users(:one)
          comment = @item.comments.create!(user: users(:one), body: "<p>Same</p>")

          patch tool_todo_item_comment_path(@tool, @item, comment), params: { body: "<p>Same</p><p></p>" }

          assert_response :success
          assert_nil comment.reload.edited_at
          assert_select "[data-comment-edited]", false
        end

        test "update notifies only newly mentioned collaborators" do
          third = User.create!(first_name: "Third", last_name: "User", email_address: "third-todo@example.com", password: "password123")
          @tool.collaborators.create!(user: third, role: "collaborator")
          sign_in_as users(:one)

          comment = @item.comments.create!(
            user: users(:one),
            body: %(<p>Hi <span data-id="#{users(:two).id}" class="mention">@#{users(:two).name}</span></p>)
          )
          users(:two).notifications.delete_all
          third.notifications.delete_all

          patch tool_todo_item_comment_path(@tool, @item, comment),
            params: { body: %(<p>Hi <span data-id="#{users(:two).id}" class="mention">@#{users(:two).name}</span> and <span data-id="#{third.id}" class="mention">@#{third.name}</span></p>) }

          assert_response :success
          assert_equal 0, users(:two).notifications.count
          assert_equal 1, third.notifications.count
          assert_kind_of MentionNotifier, third.notifications.reload.last.event
        end

        test "forbid responds with 403 for turbo_stream and 403 json for json" do
          comment = todo_comments(:first_comment)
          sign_in_as users(:two)

          patch tool_todo_item_comment_path(@tool, @item, comment), params: { body: "<p>Nope</p>" }, as: :turbo_stream
          assert_response :forbidden

          patch tool_todo_item_comment_path(@tool, @item, comment), params: { body: "<p>Nope</p>" }, as: :json
          assert_response :forbidden
          assert_equal "Only the author can edit this comment", response.parsed_body["error"]
        end
      end
    end
  end
end
