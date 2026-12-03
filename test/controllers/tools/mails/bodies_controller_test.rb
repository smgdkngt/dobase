# frozen_string_literal: true

require "test_helper"

module Tools
  module Mails
    class BodiesControllerTest < ActionDispatch::IntegrationTest
      setup do
        sign_in_as users(:one)
        @tool = tools(:my_mail)
        @account = @tool.mail_account
        @message = mails_messages(:inbox_unread)
        @message.update!(body_html: %(<p>Unique message body</p><img src="https://tracker.example/logo.png">))
      end

      test "page carries one copy of the HTML and show returns the version with remote images" do
        get tool_mail_path(@tool, @message)

        assert_response :success
        assert_equal 1, response.body.scan("Unique message body").size
        assert_not_includes response.body, "https://tracker.example/logo.png"
        assert_select "[data-email-frame-images-url-value=?]", tool_mail_body_path(@tool, @message, fold_quote: 1)

        get tool_mail_body_path(@tool, @message, fold_quote: 1), as: :json

        assert_response :success
        assert_equal "application/json", response.media_type
        srcdoc = response.parsed_body["srcdoc"]
        assert_includes srcdoc, "<p>Unique message body</p>"
        assert_includes srcdoc, %(src="https://tracker.example/logo.png")
        assert_not_includes srcdoc, "Content-Security-Policy"
      end

      test "trusted sender and image-free messages carry one copy of the HTML and no fetch url" do
        @account.trusted_senders.create!(email_address: @message.from_address)
        get tool_mail_path(@tool, @message)

        assert_equal 1, response.body.scan("Unique message body").size
        assert_select "[data-email-frame-images-url-value]", count: 0
        assert_select "iframe[srcdoc*='https://tracker.example/logo.png']"

        @message.update!(body_html: "<p>Plain html body</p>")
        get tool_mail_path(@tool, @message)

        assert_equal 1, response.body.scan("Plain html body").size
        assert_select "[data-email-frame-images-url-value]", count: 0
        assert_includes css_select("iframe[data-email-frame-target='frame']").first["srcdoc"], "Content-Security-Policy"
      end

      test "show respects fold_quote and keeps inline attachment links" do
        @message.update!(body_html: %(<p>Sounds good</p><img src="cid:logo@example.com"><img src="https://tracker.example/logo.png"><div class="gmail_quote"><div class="gmail_attr">On Mon, Ann wrote:</div><blockquote class="gmail_quote">Lunch?</blockquote></div>))
        logo = @message.attachments.create!(filename: "logo.png", content_type: "image/png", file_size: 3, content_id: "logo@example.com")
        logo.file.attach(io: StringIO.new("PNG"), filename: "logo.png", content_type: "image/png")

        get tool_mail_body_path(@tool, @message, fold_quote: 1), as: :json
        folded = response.parsed_body["srcdoc"]
        assert_includes folded, %(class="mail-quote")
        assert_includes folded, %(src="#{tool_file_download_path(@tool, logo.file.attachment)}")
        assert_includes folded, %(src="https://tracker.example/logo.png")

        get tool_mail_body_path(@tool, @message), as: :json
        unfolded = response.parsed_body["srcdoc"]
        assert_not_includes unfolded, %(class="mail-quote")
        assert_includes unfolded, %(src="https://tracker.example/logo.png")
      end

      test "show leaves unread mail unread and does not update last_visited_path" do
        users(:one).update_column(:last_visited_path, tool_mails_path(@tool))

        get tool_mail_body_path(@tool, @message)

        assert_response :success
        assert_equal "application/json", response.media_type
        assert_not @message.reload.read?
        assert_equal tool_mails_path(@tool), users(:one).reload.last_visited_path
      end

      test "show enforces authentication, tool authorization and account scope" do
        get tool_mail_body_path(@tool, mails_messages(:other_inbox)), as: :json
        assert_response :not_found

        get tool_mail_body_path(tools(:project_board), @message), as: :json
        assert_response :not_found

        get tool_mail_body_path(@tool, @message), headers: api_headers(users(:one)), as: :json
        assert_response :forbidden

        sign_in_as users(:two)
        get tool_mail_body_path(@tool, @message), as: :json
        assert_response :forbidden

        sign_out
        get tool_mail_body_path(@tool, @message), as: :json
        assert_response :unauthorized
      end
    end
  end
end
