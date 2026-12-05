# frozen_string_literal: true

require "test_helper"

module Tools
  module Mails
    class OriginalsControllerTest < ActionDispatch::IntegrationTest
      RAW = "From: Friendly Sender <sender@example.com>\r\nTo: testuser@example.com\r\nSubject: Welcome to Dobase\r\n" \
            "Message-ID: <msg-001@example.com>\r\n\r\nWelcome to Dob\xE4se!\r\n".b

      setup do
        sign_in_as users(:one)
        @tool = tools(:my_mail)
        @message = mails_messages(:inbox_unread)
        @server = FakeImapServer.new(messages: { [ "INBOX", @message.uid ] => RAW })
      end

      test "shows the source fetched from the mail server in the dialog's frame, without marking it read" do
        connect_to_imap(@server) do
          get tool_mail_original_path(@tool, @message), headers: { "Turbo-Frame" => "mail_original_#{@tool.id}" }
        end

        assert_response :success
        assert_equal [ "INBOX" ], @server.selected
        assert_select "turbo-frame#mail_original_#{@tool.id}"
        assert_select "pre.mail-original-source", text: /Subject: Welcome to Dobase/
        assert_select "a[href=?][download=?]", tool_mail_original_path(@tool, @message, format: :eml), "Welcome to Dobase.eml"
        assert_not @message.reload.read?
      end

      test "downloads the exact bytes as an .eml file" do
        connect_to_imap(@server) do
          get tool_mail_original_path(@tool, @message, format: :eml)
        end

        assert_response :success
        assert_equal "message/rfc822", response.media_type
        assert_match(/attachment; filename="Welcome to Dobase.eml"/, response.headers["Content-Disposition"])
        assert_equal RAW, response.body.b
      end

      test "a message gone from its UID is found by its Message-ID" do
        server = FakeImapServer.new(message_ids: { [ "INBOX", "<msg-001@example.com>" ] => [ 555 ] }, messages: { [ "INBOX", 555 ] => RAW })

        connect_to_imap(server) do
          get tool_mail_original_path(@tool, @message, format: :json)
        end

        assert_response :success
        assert_includes response.parsed_body["raw"], "Subject: Welcome to Dobase"
      end

      test "says so when the message isn't on the mail server" do
        connect_to_imap(FakeImapServer.new) do
          get tool_mail_original_path(@tool, @message), headers: { "Turbo-Frame" => "mail_original_#{@tool.id}" }
        end
        assert_response :success
        assert_includes response.body, "This message wasn&#39;t found on the mail server."

        connect_to_imap(FakeImapServer.new) do
          get tool_mail_original_path(@tool, @message, format: :json)
        end
        assert_response :not_found
      end

      test "a mail server that turns the login down is a bad gateway" do
        connect_to_imap(FakeImapServer.new(refuses_login: "Invalid credentials")) do
          get tool_mail_original_path(@tool, @message, format: :json)
        end

        assert_response :bad_gateway
      end

      test "a read token gets the source and the .eml file" do
        headers = api_headers(users(:one), permission: "read")

        connect_to_imap(@server) do
          get tool_mail_original_path(@tool, @message), headers: headers
        end
        assert_response :success
        body = response.parsed_body
        assert_equal @message.id, body["id"]
        assert_equal "Welcome to Dobase.eml", body["filename"]
        assert_equal tool_mail_original_url(@tool, @message, format: :eml), body["download_url"]
        assert body["raw"].valid_encoding?
        assert_includes body["raw"], "Welcome to Dob"

        connect_to_imap(@server) do
          get tool_mail_original_path(@tool, @message, format: :eml), headers: headers.merge("Accept" => "*/*")
        end
        assert_response :success
        assert_equal RAW, response.body.b
      end

      test "the JSON holds the start of a big message, with its size and where to download it whole" do
        big = "Subject: Big\r\n\r\n" + ("x" * OriginalsController::RAW_PREVIEW_LIMIT)
        server = FakeImapServer.new(messages: { [ "INBOX", @message.uid ] => big })

        connect_to_imap(server) do
          get tool_mail_original_path(@tool, @message, format: :json), headers: api_headers(users(:one), permission: "read")
        end

        assert_response :success
        body = response.parsed_body
        assert body["truncated"]
        assert_equal big.bytesize, body["size"]
        assert_equal OriginalsController::RAW_PREVIEW_LIMIT, body["raw"].bytesize
        assert_equal tool_mail_original_url(@tool, @message, format: :eml), body["download_url"]

        connect_to_imap(@server) do
          get tool_mail_original_path(@tool, @message, format: :json), headers: api_headers(users(:one), permission: "read")
        end

        assert_not response.parsed_body["truncated"]
        assert_equal RAW.bytesize, response.parsed_body["size"]
      end

      test "nobody gets the source of mail in a tool they aren't on" do
        other = mails_messages(:other_inbox)

        get tool_mail_original_path(tools(:other_mail), other)
        assert_redirected_to root_path

        get tool_mail_original_path(tools(:other_mail), other, format: :json), headers: api_headers(users(:one))
        assert_response :forbidden
      end

      test "is switched off in the demo" do
        in_demo_mode do
          get tool_mail_original_path(@tool, @message, format: :json)
        end

        assert_response :forbidden
      end
    end
  end
end
