# frozen_string_literal: true

require "test_helper"

module Mails
  class ListUnsubscribeTest < ActiveSupport::TestCase
    setup do
      @account = mails_accounts(:primary)
    end

    test "the List-Unsubscribe header is kept when mail is synced" do
      raw = newsletter("<mailto:leave@lists.example?subject=unsubscribe>, <https://lists.example/leave?id=7>")

      IncomingMessage.new(@account).save(fetched(raw, "<news-1@lists.example>"), "INBOX")

      message = @account.messages.find_by!(message_id: "news-1@lists.example")
      assert_equal "<mailto:leave@lists.example?subject=unsubscribe>, <https://lists.example/leave?id=7>", message.list_unsubscribe
    end

    test "mail without the header keeps nothing" do
      IncomingMessage.new(@account).save(fetched(newsletter(nil), "<news-2@lists.example>"), "INBOX")

      assert_nil @account.messages.find_by!(message_id: "news-2@lists.example").list_unsubscribe
    end

    test "an https address is preferred over a mail address" do
      target = message_with("<mailto:leave@lists.example>, <https://lists.example/leave?id=7>").unsubscribe_target

      assert_equal({ type: :https, url: "https://lists.example/leave?id=7" }, target)
    end

    test "a mail address becomes mail to write, with its subject and text" do
      target = message_with("<mailto:leave@lists.example?subject=Unsubscribe%20me&body=Please%20remove%0Ame>").unsubscribe_target

      assert_equal :mailto, target[:type]
      assert_equal "leave@lists.example", target[:to]
      assert_equal "Unsubscribe me", target[:subject]
      assert_equal "<p>Please remove<br>me</p>", target[:body]
    end

    test "text in a mail address's body is escaped" do
      target = message_with("<mailto:leave@lists.example?body=%3Cscript%3Ealert(1)%3C%2Fscript%3E>").unsubscribe_target

      assert_equal "<p>&lt;script&gt;alert(1)&lt;/script&gt;</p>", target[:body]
    end

    test "only https and mail addresses are offered" do
      assert_nil message_with("<http://lists.example/leave>").unsubscribe_target
      assert_nil message_with("<javascript:alert(1)>").unsubscribe_target
      assert_nil message_with("https://lists.example/leave").unsubscribe_target
      assert_nil message_with("<mailto:not-an-address>").unsubscribe_target
      assert_nil message_with(nil).unsubscribe_target
    end

    test "a draft offers no way out" do
      message = message_with("<https://lists.example/leave>")
      message.draft = true

      assert_nil message.unsubscribe_target
    end

    test "junk offers no way out" do
      message = message_with("<https://lists.example/leave>")
      message.folder = Account::JUNK

      assert_nil message.unsubscribe_target
    end

    private
      def message_with(header)
        @account.messages.new(list_unsubscribe: header)
      end

      def newsletter(header)
        headers = [ "From: News <news@lists.example>", "To: me@example.com", "Subject: This week", "MIME-Version: 1.0",
                    "Content-Type: text/plain; charset=utf-8" ]
        headers << "List-Unsubscribe: #{header}" if header
        "#{headers.join("\r\n")}\r\n\r\nNews of the week.\r\n"
      end

      def fetched(raw, message_id)
        envelope = Net::IMAP::Envelope.new(nil, "This week", [ Net::IMAP::Address.new("News", nil, "news", "lists.example") ], nil, nil,
          [ Net::IMAP::Address.new(nil, nil, "me", "example.com") ], nil, nil, nil, message_id)
        Net::IMAP::FetchData.new(1, { "UID" => 900, "ENVELOPE" => envelope, "FLAGS" => [], "INTERNALDATE" => Time.current, "BODY[]" => raw })
      end
  end
end
