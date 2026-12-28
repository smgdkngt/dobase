# frozen_string_literal: true

require "test_helper"

# Mail made to take more than a sync has: it is saved, and so is what comes after it
class Mails::CostlyMailTest < ActiveSupport::TestCase
  setup do
    @account = mails_accounts(:primary)
    @service = ImapSyncService.new(@account)
  end

  test "a mail of parts within parts is saved as the text it was sent as" do
    nested = (1..700).map { |n| "Content-Type: multipart/mixed; boundary=b#{n}\r\n\r\n--b#{n}\r\n" }.join + "Content-Type: text/plain\r\n\r\ndeep\r\n"

    mail = saved(nested)

    assert_includes mail.body_plain, "multipart/mixed"
    assert_operator mail.body_plain.bytesize, :<=, Mails::IncomingMessage::MAX_RAW_BYTES
  end

  test "parts within parts are counted however their boundary is written" do
    nested = (1..60).map { |n| "Content-Type: multipart/mixed; boundary*=us-ascii''b#{n}\r\n\r\n--b#{n}\r\n" }.join

    assert @service.send(:incoming_message).send(:too_deep?, nested.b)
  end

  test "a mail of an ordinary depth is read" do
    mail = saved("Content-Type: multipart/mixed; boundary=a\r\n\r\n--a\r\nContent-Type: multipart/alternative; boundary=b\r\n\r\n--b\r\nContent-Type: text/plain\r\n\r\nHello\r\n--b--\r\n--a--\r\n")

    assert_equal "Hello", mail.body_plain.strip
  end

  test "a mail that can't be saved for any reason is reported and leaves the rest alone" do
    [ SystemStackError, Timeout::Error, ArgumentError ].each do |failure|
      incoming = Object.new
      incoming.define_singleton_method(:save) { |*| raise failure, "no" }
      @service.instance_variable_set(:@incoming_message, incoming)

      assert_error_reported(failure) { @service.send(:save_message, fetched("x"), "INBOX") }
    end
  end

  test "no more attachments are saved than a sync has time for" do
    parts = "--a\r\nContent-Type: text/plain\r\nContent-Disposition: attachment; filename=a.txt\r\n\r\nx\r\n" * 4
    most = Mails::IncomingMessage::MAX_ATTACHMENTS
    silence_warnings { Mails::IncomingMessage.const_set(:MAX_ATTACHMENTS, 3) }

    assert_equal 3, saved("Content-Type: multipart/mixed; boundary=a\r\n\r\n#{parts}--a--\r\n").attachments.count
  ensure
    silence_warnings { Mails::IncomingMessage.const_set(:MAX_ATTACHMENTS, most) }
  end

  test "HTML of more elements than are read, or nested deeper, is there as far as it goes" do
    most = Mails::BoundedHtml::MAX_TAGS
    silence_warnings { Mails::BoundedHtml.const_set(:MAX_TAGS, 1000) }
    many = saved("Content-Type: text/html\r\n\r\n<p>First</p>#{"<b>x</b>" * 1200}")
    deep = saved("Content-Type: text/html\r\n\r\n#{"<div>" * 600}Down here")

    assert many.body_plain.start_with?("First") && many.body_plain.end_with?("[…]")
    assert Mails::ReadableHtml.new(many.body_html).to_s.end_with?("<p>[…]</p>")
    assert_equal "Down here", deep.body_plain
    assert_equal "Down here", Mails::ReadableHtml.new(deep.body_html).to_s
  ensure
    silence_warnings { Mails::BoundedHtml.const_set(:MAX_TAGS, most) }
  end

  test "many mails forwarded in one, and a text about parts, are read as they are" do
    forwarded = (1..60).map do |n|
      "--out\r\nContent-Type: message/rfc822\r\nContent-Disposition: attachment; filename=#{n}.eml\r\n\r\nSubject: #{n}\r\nContent-Type: multipart/mixed; boundary=m#{n}\r\n\r\n" \
        "--m#{n}\r\nContent-Type: multipart/alternative; boundary=\"a#{n}\"\r\n\r\n--a#{n}\r\nContent-Type: text/plain\r\n\r\nHi\r\n--a#{n}--\r\n--m#{n}--\r\n"
    end
    mail = saved("Content-Type: multipart/mixed; boundary=out\r\n\r\n--out\r\nContent-Type: text/plain\r\n\r\nSee these\r\n#{forwarded.join}--out--\r\n")
    about = saved("Content-Type: text/plain\r\n\r\n#{"Content-Type: multipart/mixed; boundary=x\r\n" * 200}")

    assert_equal [ "See these", 60 ], [ mail.body_plain.strip, mail.attachments.count ]
    assert about.body_plain.start_with?("Content-Type: multipart/mixed")
  end

  test "a mail that was read before keeps its text when it can't be read again, and one that never could isn't tried forever" do
    raw = "Content-Type: text/html\r\n\r\n<p>Hello</p>"
    good = saved(raw)
    incoming = @service.send(:incoming_message)
    incoming.define_singleton_method(:read_message) { |_| raise Timeout::Error }

    @service.send(:save_message, fetched(raw), "INBOX")
    assert_equal "<p>Hello</p>", good.reload.body_html.strip

    other = "#{raw}<p>Other</p>"
    unread = saved(other)
    assert_nil unread.body_html
    incoming.singleton_class.remove_method(:read_message)
    @service.send(:save_message, fetched(other), "INBOX")
    assert_includes unread.reload.body_html, "Other"

    unread.update_columns(body_html: nil, body_plain: other, created_at: 2.hours.ago)
    incoming.define_singleton_method(:read_message) { |_| flunk "tried again" }
    @service.send(:save_message, fetched(other), "INBOX")
  end

  private
    def fetched(raw)
      from = [ Net::IMAP::Address.new("Ann", nil, "ann", "example.com") ]
      envelope = Net::IMAP::Envelope.new(Time.current.rfc2822, "Costly", from, from, from, from, nil, nil, nil, "<costly-#{raw.hash}@example.com>")
      Net::IMAP::FetchData.new(1, { "UID" => 9_001, "ENVELOPE" => envelope, "FLAGS" => [], "INTERNALDATE" => Time.current, "BODY[]" => raw })
    end

    # In a thread, whose stack is as small as a job's
    def saved(raw)
      @service.send(:save_message, fetched(raw), "INBOX")
      @account.messages.find_by!(subject: "Costly", message_id: "costly-#{raw.hash}@example.com")
    end
end
