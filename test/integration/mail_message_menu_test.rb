# frozen_string_literal: true

require "test_helper"

class MailMessageMenuTest < ActionDispatch::IntegrationTest
  setup do
    sign_in_as users(:one)
    @tool = tools(:my_mail)
    @first = mails_messages(:inbox_unread)
    @first.update!(cc_addresses: '["colleague@example.com"]')
    @first.attachments.create!(filename: "contract.pdf", content_type: "application/pdf", file_size: 3)
      .file.attach(io: StringIO.new("PDF"), filename: "contract.pdf", content_type: "application/pdf")
    @last = @first.account.messages.create!(subject: "Re: Welcome to Dobase", from_address: "testuser@example.com", folder: "INBOX",
      message_id: "<reply-001@example.com>", in_reply_to: @first.message_id, thread_id: @first.thread_id, sent_at: Time.current,
      to_addresses: '["sender@example.com"]', body_plain: "Thanks")
  end

  test "every message in a conversation has a menu about that message" do
    get tool_mail_path(@tool, @last)
    assert_response :success

    menu = menu_of(@first)
    assert_includes menu, new_tool_mail_path(@tool, reply_to: @first.id, folder: "inbox")
    assert_includes menu, new_tool_mail_path(@tool, reply_to: @first.id, folder: "inbox", reply_all: true)
    assert_includes menu, new_tool_mail_path(@tool, forward: @first.id, folder: "inbox")
    assert_includes menu, tool_mail_print_path(@tool, @first)
    assert_includes menu, tool_mail_original_path(@tool, @first)
    assert_includes menu, "Save attachments to Files"

    last_menu = menu_of(@last)
    assert_includes last_menu, new_tool_mail_path(@tool, reply_to: @last.id, folder: "inbox")
    assert_not_includes last_menu, "reply_all=true"
    assert_not_includes last_menu, "Save attachments to Files"

    assert_select "#mail-message-#{@first.id}[data-context-menu] [data-action='context-menu#show']"
    assert_select "dialog#mail-original-dialog-#{@tool.id} turbo-frame#mail_original_#{@tool.id}"
    assert_select "[data-mail-save-attachments-target='choice'][data-upload-url=?]", tool_files_uploads_path(tools(:my_files))
  end

  test "the demo offers neither the original nor saving to Files" do
    in_demo_mode { get tool_mail_path(@tool, @last) }

    menu = menu_of(@first)
    assert_not_includes menu, tool_mail_original_path(@tool, @first)
    assert_not_includes menu, "Save attachments to Files"
  end

  test "saving a message's attachments keeps its files, not the pictures in its text" do
    @first.update!(body_html: %(<p>Hi</p><img src="cid:logo@example.com">))
    @first.attachments.create!(filename: "logo.png", content_type: "image/png", file_size: 3, content_id: "logo@example.com")
      .file.attach(io: StringIO.new("PNG"), filename: "logo.png", content_type: "image/png")
    files = tools(:my_files)

    assert_difference -> { files.file_items.count }, 1 do
      post tool_files_uploads_path(files), params: { dropped: Dropped.sgid_for(@first.reload) }, as: :json
    end

    assert_response :created
    assert_equal [ "contract.pdf" ], response.parsed_body.map { |file| file["name"] }
    assert_equal @first.attachments.find_by(filename: "contract.pdf").file.blob, files.file_items.order(:id).last.file.blob
  end

  private
    def menu_of(message)
      fragment = Nokogiri::HTML5.parse(response.body).at_css("#mail-message-#{message.id} > template[data-context-menu-items]")
      assert fragment, "no menu on message #{message.id}"
      CGI.unescapeHTML(fragment.inner_html)
    end
end
