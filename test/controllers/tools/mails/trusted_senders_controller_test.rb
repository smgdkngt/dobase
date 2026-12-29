# frozen_string_literal: true

require "test_helper"

module Tools
  module Mails
    class TrustedSendersControllerTest < ActionDispatch::IntegrationTest
      setup do
        sign_in_as users(:one)
        @tool = tools(:my_mail)
        @account = @tool.mail_account
        @message = mails_messages(:inbox_unread)
        @message.update!(body_html: %(<p>Hello</p><img src="https://tracker.example.com/logo.png">))
      end

      test "images are hidden until the sender is trusted" do
        get tool_mail_path(@tool, @message)

        assert_select "iframe[srcdoc*='data-blocked-src']"
        assert_select "button[aria-label='Always show images from sender@example.com']", text: "Always for this sender"
      end

      test "create trusts the sender, and their mail shows its images" do
        post tool_mail_trusted_sender_path(@tool, @message)

        assert @account.trusts?("Sender@Example.com")
        get tool_mail_path(@tool, @message)
        assert_select "iframe[srcdoc*='https://tracker.example.com/logo.png']"
        # Said in passing, not in a box above every mail of theirs
        assert_select ".email-images-note-quiet", text: /Images shown for this sender/
        assert_select "button[aria-label='Stop showing images from sender@example.com']", text: "Stop"
      end

      test "create twice keeps one trusted sender" do
        2.times { post tool_mail_trusted_sender_path(@tool, @message) }

        assert_equal 1, @account.trusted_senders.count
      end

      test "destroy stops trusting the sender" do
        @account.trusted_senders.create!(email_address: "SENDER@example.com")

        delete tool_mail_trusted_sender_path(@tool, @message)

        assert_not @account.trusts?("sender@example.com")
      end

      # A tile that is part of the workspace's page sends its forms from the workspace's
      # address. Sent back there, a tile is sent on to the start page, which shows a
      # tile nothing but "Create your first tool".
      test "from a tile in the workspace's page it leads back to where the tile is" do
        open_mail = tool_mail_path(@tool, @message, folder: "inbox")

        post tool_mail_trusted_sender_path(@tool, @message),
             headers: { "Referer" => workspace_url, "X-Tile" => "1", "X-Tile-Address" => open_mail }

        assert_redirected_to open_mail
        follow_redirect! headers: { "X-Tile" => "1" }
        assert_response :success
        assert_select ".email-images-note-quiet", text: /Images shown for this sender/
        assert_select "button", text: /Create your first tool/, count: 0
      end

      test "from a tile that doesn't say where it is, it leads to the mail" do
        @account.trusted_senders.create!(email_address: "sender@example.com")

        delete tool_mail_trusted_sender_path(@tool, @message), headers: { "Referer" => workspace_url, "X-Tile" => "1" }

        assert_redirected_to tool_mail_path(@tool, @message)
      end

      test "a tile is only sent back to a page of the tool it is about" do
        [ "https://elsewhere.example/tools/#{@tool.id}/mails", "//elsewhere.example", "/profile", tool_path(tools(:project_board)) ].each do |address|
          post tool_mail_trusted_sender_path(@tool, @message),
               headers: { "Referer" => workspace_url, "X-Tile" => "1", "X-Tile-Address" => address }

          assert_redirected_to tool_mail_path(@tool, @message), "sent to #{address}"
        end
      end

      test "from a page of its own it leads back to that page" do
        post tool_mail_trusted_sender_path(@tool, @message), headers: { "Referer" => tool_mails_url(@tool, folder: "archive") }

        assert_redirected_to tool_mails_url(@tool, folder: "archive")
      end

      test "your own mail shows its images, and mail that came in under your address doesn't" do
        own = mails_messages(:sent_message)
        own.update!(from_address: "TestUser@example.com")
        @message.update!(from_address: "TestUser@example.com")

        assert own.shows_images?
        assert_not @message.shows_images?

        @account.trusted_senders.create!(email_address: "testuser@example.com")
        assert @message.reload.shows_images?
      end

      test "your own mail waits with the images of the mail it carries along, until that sender is trusted" do
        sent = mails_messages(:sent_message)
        sent.update!(quoted_message: @message, in_reply_to: @message.message_id, body_html: ::Mails::Quote.new(@message).to_html)

        get tool_mail_path(@tool, sent)
        assert_select "iframe[srcdoc*='src=\"https://tracker.example.com']", count: 0
        assert_select "iframe[srcdoc*='data-blocked-src']"

        @account.trusted_senders.create!(email_address: "sender@example.com")
        assert sent.reload.shows_images?
      end

      test "so does mail sent from another program, by what is in it" do
        sent = mails_messages(:sent_message)
        picture = %(<img src="https://tracker.example.com/logo.png">)
        {
          %(<p>Hi</p>#{picture}) => true,
          %(<p>Hi</p><blockquote type="cite">#{picture}</blockquote>) => false,
          %(<p>Hi</p><div class="gmail_quote">#{picture}</div>) => false,
          %(<p>---------- Forwarded message ----------</p>#{picture}) => false,
          %(<p>Begin forwarded message:</p>#{picture}) => false
        }.each do |html, shown|
          sent.update!(body_html: html)
          assert_equal shown, sent.shows_images?, html
        end

        # Outlook marks its quote with nothing, but says what it answers
        sent.update!(body_html: "<p>Hi</p>#{picture}", in_reply_to: @message.message_id)
        assert_not sent.shows_images?
      end

      test "a message from another account's mail trusts nobody" do
        post tool_mail_trusted_sender_path(@tool, mails_messages(:other_inbox))

        assert_empty @account.trusted_senders
      end
    end
  end
end
