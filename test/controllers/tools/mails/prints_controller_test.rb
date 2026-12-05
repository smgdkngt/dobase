# frozen_string_literal: true

require "test_helper"

module Tools
  module Mails
    class PrintsControllerTest < ActionDispatch::IntegrationTest
      setup do
        sign_in_as users(:one)
        @tool = tools(:my_mail)
        @message = mails_messages(:inbox_unread)
      end

      test "shows one message on a page of its own to print" do
        @message.attachments.create!(filename: "notes.txt", content_type: "text/plain", file_size: 5)

        get tool_mail_print_path(@tool, @message)

        assert_response :success
        assert_select "body.mail-print-page"
        assert_select "aside.sidebar", count: 0
        assert_select "h1.mail-print-subject", text: "Welcome to Dobase"
        assert_select ".mail-print-headers dd", text: /Friendly Sender/
        assert_select ".mail-print-headers dd", text: /testuser@example\.com/
        assert_select ".mail-print-attachments li", text: /notes\.txt/
        assert_select "[data-action='click->mail-print#print']"
        assert_not @message.reload.read?
      end

      test "only for mail of a tool someone is on, and never with a token" do
        other = mails_messages(:other_inbox)
        get tool_mail_print_path(tools(:other_mail), other)
        assert_redirected_to root_path

        get tool_mail_print_path(@tool, @message), headers: api_headers(users(:one), permission: "read")
        assert_response :forbidden
      end
    end
  end
end
