# frozen_string_literal: true

require "test_helper"

module Tools
  module Mails
    class QuotesControllerTest < ActionDispatch::IntegrationTest
      setup do
        @user = users(:one)
        @tool = tools(:my_mail)
        sign_in_as @user
      end

      test "show renders the open compose quote partial without updating last_visited_path" do
        message = mails_messages(:inbox_read)
        message.update!(body_html: "<p>Lunch on Friday?</p>")
        @user.update_column(:last_visited_path, tool_mails_path(@tool))

        get tool_mail_quote_path(@tool, message)

        assert_response :success
        assert_select "input[type=hidden][name=quoted_message_id][value=?]", message.id.to_s
        assert_select "details.compose-quote[open]" do
          assert_select "iframe[srcdoc*=?]", "Lunch on Friday?"
          assert_select "button.compose-quote-remove[data-compose-answered-url-param=?]", tool_mail_quote_path(@tool, message, excluded: 1), text: "Remove quote"
        end
        assert_select "input[name=quote_html]", count: 0
        assert_equal tool_mails_path(@tool), @user.reload.last_visited_path
      end

      test "show with excluded renders the closed answered mail partial with a restore button" do
        message = mails_messages(:inbox_unread)
        message.update!(body_html: "<p>Welcome aboard</p>")

        get tool_mail_quote_path(@tool, message, excluded: 1)

        assert_response :success
        assert_select "details.compose-answered:not([open])", count: 1 do
          assert_select "summary", text: /In reply to Friendly Sender/
          assert_select "summary .badge", text: "Not sent along"
          assert_select "iframe[srcdoc*=?]", "Welcome aboard"
          assert_select "input, textarea, select, form", count: 0
        end
        assert_select "button[type=button][data-compose-quote-url-param=?]", tool_mail_quote_path(@tool, message), text: "Quote it after all"
        assert_select "input[name=quoted_message_id]", count: 0
      end

      test "show refuses drafts and messages from another account" do
        get tool_mail_quote_path(@tool, mails_messages(:draft_message))
        assert_redirected_to root_path

        get tool_mail_quote_path(@tool, mails_messages(:other_inbox))
        assert_redirected_to root_path
      end

      test "show refuses users without access to the tool" do
        sign_in_as users(:two)

        get tool_mail_quote_path(@tool, mails_messages(:inbox_read))
        assert_redirected_to root_path
      end
    end
  end
end
