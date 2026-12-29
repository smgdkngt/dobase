# frozen_string_literal: true

require "test_helper"

module Mails
  class MessageTest < ActiveSupport::TestCase
    include ActionCable::TestHelper
    setup do
      @message = mails_messages(:inbox_unread)
    end

    test "remembers when a message went to the trash, and forgets it on restore" do
      trashed_at = Time.current.change(usec: 0)
      travel_to trashed_at do
        @message.update!(trashed: true)
        assert_equal trashed_at, @message.trashed_at
      end

      travel_to trashed_at + 1.day do
        @message.update!(read: true)
        assert_equal trashed_at, @message.reload.trashed_at
      end

      @message.update!(trashed: false)
      assert_nil @message.reload.trashed_at
    end

    test "a reply references the message's ancestors and then the message" do
      assert_equal "<msg-001@example.com>", @message.reply_references

      @message.in_reply_to = "<parent@example.com>"
      assert_equal "<parent@example.com> <msg-001@example.com>", @message.reply_references

      @message.references = "<root@example.com> <parent@example.com>"
      assert_equal "<root@example.com> <parent@example.com> <msg-001@example.com>", @message.reply_references
    end

    test "an Outlook picture saved before Content-IDs were kept is found by its file name" do
      @message.update!(body_html: %(<img src="cid:image001.png@01DD4FFC.8E9C6530"><img src="cid:missing@example.com">))
      logo = @message.attachments.create!(filename: "image001.png", content_type: "image/png", file_size: 3)
      logo.file.attach(io: StringIO.new("PNG"), filename: "image001.png", content_type: "image/png")

      assert_equal({ "image001.png@01dd4ffc.8e9c6530" => logo }, @message.inline_images)
      assert_equal %(<img src="/image001.png"><img src="cid:missing@example.com">), @message.body_html_with_image_urls { |image| "/#{image.filename}" }
      assert_empty @message.listed_attachments
    end

    test "a picture is linked without reading its file, so one gone from storage doesn't stop the message" do
      @message.update!(body_html: %(<p>Hello</p><img src="cid:logo@example.com">))
      logo = @message.attachments.create!(filename: "logo.png", content_type: "image/png", file_size: 3, content_id: "logo@example.com")
      logo.file.attach(io: StringIO.new("PNG"), filename: "logo.png", content_type: "image/png")
      logo.file.blob.service.delete(logo.file.blob.key)

      assert_equal %(<p>Hello</p><img src="/logo.png">), @message.body_html_with_image_urls { |image| "/#{image.filename}" }
    end

    test "reading a message tells its tool's people how much unread mail they have left" do
      user = @message.account.tool.users.first
      unread = user.unread_mail_count

      assert_broadcast_on("notifications:#{user.id}", { type: "unread_mail", count: unread - 1 }) do
        @message.mark_as_read!
      end
    end

    test "a draft goes out with its quote as it was changed, kept the way mail is shown" do
      draft = mails_messages(:draft_message)
      @message.update!(body_html: "<p>Lunch?</p><p>The password is hunter2</p>")
      draft.update!(quoted_message: @message, quote_html: %(<p>Ann wrote:</p><blockquote type="cite"><p onclick="steal()">Lunch?</p><script>steal()</script></blockquote>))

      assert_equal %(<p>Ann wrote:</p><blockquote type="cite"><p>Lunch?</p></blockquote>), draft.quote_html
      assert Mails::Quote.of(draft).edited?
      assert_equal %(#{draft.body_html}<p>Ann wrote:</p><blockquote type="cite"><p>Lunch?</p></blockquote>), draft.outgoing_html

      # Nothing given is the quoted mail as it was written again
      draft.update!(quote_html: "")
      assert_nil draft.quote_html
      assert_not Mails::Quote.of(draft).edited?
      assert_match "hunter2", draft.outgoing_html
    end

    test "a picture is part of the text when the text shows it, not when a comment names it" do
      @message.attachments.create!(filename: "shown.png", content_type: "image/png", file_size: 3, content_id: "shown")
      @message.attachments.create!(filename: "unseen.png", content_type: "image/png", file_size: 3, content_id: "unseen")
      @message.attachments.each { |attachment| attachment.file.attach(io: StringIO.new("png"), filename: attachment.filename, content_type: "image/png") }
      @message.update!(body_html: %(<p>Hi</p><img src="cid:shown"><!-- cid:unseen --><script>"cid:unseen"</script>))

      message = Mails::Message.find(@message.id)
      assert_equal [ "shown.png" ], message.inline_images.values.map(&:filename)
      assert_equal [ "unseen.png" ], message.listed_attachments.map(&:filename)
      assert_equal [ "shown.png" ], Mails::Quote.new(message).inline_images.map { |image| image[:filename] }
    end

    test "a picture is found by its ID however the HTML writes the signs in it" do
      attachment = @message.attachments.create!(filename: "photo.png", content_type: "image/png", file_size: 3, content_id: "a&b@x")
      attachment.file.attach(io: StringIO.new("png"), filename: "photo.png", content_type: "image/png")

      %w[a&b@x a&amp;b@x a&amp;b&#64;x a%26b@x].each do |id|
        @message.update!(body_html: %(<p>Hi</p><img src="cid:#{id}">))
        quote = Mails::Quote.new(Mails::Message.find(@message.id))

        assert_equal [ "photo.png" ], quote.inline_images.map { |image| image[:filename] }, id
        assert_includes quote.to_html, %(src="cid:quote-#{attachment.id}@dobase"), id
      end
    end

    test "a reply names the messages a header has room for" do
      ids = (1..3_000).map { |number| "<id-#{number}@example.com>" }
      @message.update!(references: [ *ids, "<#{"a" * 3_000}@example.com>", "<caf\u00e9@example.com>" ].join(" "))

      references = @message.reply_references.split
      assert_equal ids.first, references.first
      assert_equal @message.id_on_server, references.last
      assert_equal ids.last(19), references[1..-2]
      assert @message.reply_references.ascii_only?

      long = "<#{"b" * 600}@example.com>"
      @message.update!(references: nil, in_reply_to: long)
      assert_equal long, @message.reply_references.split.first

      @message.update!(references: "one@example.com <two@example.com>")
      assert_equal [ "one@example.com", "<two@example.com>", @message.id_on_server ], @message.reply_references.split
    end

    test "a file's name can't be turned around to look like another kind of file" do
      attachment = @message.attachments.create!(filename: "invoice\u202Efdp.exe", content_type: "application/octet-stream", file_size: 3)

      assert_equal "invoicefdp.exe", attachment.filename
      assert_equal "file", @message.attachments.create!(filename: "\u202E", content_type: "application/octet-stream", file_size: 3).filename
    end

    test "a quote that was changed is nothing without the mail it quotes" do
      draft = mails_messages(:draft_message)
      draft.update!(quote_html: "<p>Lunch?</p>")

      assert_nil Mails::Quote.of(draft)
      assert_equal draft.body_html, draft.outgoing_html
    end

    test "a draft whose quoted mail was deleted has no quote" do
      draft = mails_messages(:draft_message)
      draft.update!(quoted_message: @message)

      @message.destroy

      assert_nil draft.reload.quoted_message
      assert_equal draft.body_html, draft.outgoing_html
    end

    test "the start of a message is its own words on one line, without the mail it quotes" do
      account = mails_accounts(:primary)
      plain = account.messages.new(body_plain: "Booked for Thursday.\n\nAnn\n\nOn Monday, Test User wrote:\n> Can you book it?")
      assert_equal "Booked for Thursday. Ann", plain.snippet

      html = account.messages.new(body_html: %(<p>See you <b>there</b>.</p><div class="gmail_quote"><div class="gmail_attr">On Mon, Ann wrote:</div><blockquote class="gmail_quote">Shall we meet?</blockquote></div>))
      assert_equal "See you there.", html.snippet

      long = account.messages.new(body_plain: "word " * 200)
      assert_operator long.snippet.length, :<=, 200

      assert_equal "", account.messages.new.snippet
    end

    test "preview and snippet strip invisible padding characters and collapse Unicode whitespace" do
      account = mails_accounts(:primary)
      padded = "\u00A0\u034F\u200C\u00AD\uFEFF\u115F\u1160\u3164\uFFA0\u2800  Beste,\u00A0\u200B\u00A0Je\u3000bestelling\n\tis onderweg!\u00A0\u200C"
      message = account.messages.new(body_plain: padded)

      assert_equal "Beste, Je bestelling is onderweg!", message.preview
      assert_equal "Beste, Je bestelling is onderweg!", message.snippet

      html_padded = account.messages.new(body_html: "<p>\u00A0\u034F\u200C\u2800Beste,\u00A0klant</p>")
      assert_equal "Beste, klant", html_padded.snippet

      blank_padding = account.messages.new(body_plain: "\u00A0\u034F\u200C\u2800\u3164 ")
      assert_equal "", blank_padding.preview
      assert_equal "", blank_padding.snippet
    end

    test "preview keeps ZWJ/ZWNJ between visible characters, flag tags, and turns blank fillers into spaces" do
      account = mails_accounts(:primary)

      family = account.messages.new(body_plain: "Groeten van 👨‍👩‍👧 en 🏳️‍🌈")
      assert_equal "Groeten van 👨‍👩‍👧 en 🏳️‍🌈", family.preview

      persian = account.messages.new(body_plain: "من می‌خواهم این پیام را بخوانم")
      assert_equal "من می‌خواهم این پیام را بخوانم", persian.preview

      scotland = account.messages.new(body_plain: "🏴󠁧󠁢󠁳󠁣󠁴󠁿 Schotland\u{E0041}\u{E0042}")
      assert_equal "🏴󠁧󠁢󠁳󠁣󠁴󠁿 Schotland", scotland.preview

      fillers = account.messages.new(body_plain: "alpha\u115Fbeta\u1160gamma\u3164delta\uFFA0epsilon\u2800zeta")
      assert_equal "alpha beta gamma delta epsilon zeta", fillers.preview

      preheader = account.messages.new(body_plain: "\u200C\u00A0\u200C\u00A0\u034F\u200CBeste klant\u200C\u00A0\u034F")
      assert_equal "Beste klant", preheader.preview
    end

    test "the ID of its own is made of what the server says of the mail, and says which it has there" do
      message = Message.new(message_id: "order-7@example.com", from_address: "ann@example.com", subject: %(Straße <a> & "b"), sent_at: Time.utc(2026, 1, 1))
      own_id = "b659cb5b60f659ebd3992473df0571ca+order-7@example.com"

      assert_equal [ own_id, "order-7@example.com" ], [ message.id_of_its_own, message.id_on_server ]
      message.message_id = own_id
      assert_equal [ own_id, "order-7@example.com" ], [ message.id_of_its_own, message.id_on_server ]

      assert_equal "544b82d8c1aa4b28c18193b04d636663+order-7@example.com", Message.new(message_id: "order-7@example.com").id_of_its_own
      # As an earlier version read the subject
      assert_equal own_id, Message.new(message_id: "order-7@example.com", from_address: "ann@example.com", subject: %(Stra\uFFFD\uFFFDe <a> & "b"), sent_at: Time.utc(2026, 1, 1)).id_of_its_own
      # A sender's own that only looks like one
      message.message_id = "#{"0" * 32}+order-7@example.com"
      assert_equal message.message_id, message.id_on_server
    end

    test "recipient_names normalizes keys,drops blanks and address-only names, and stores nil when empty" do
      @message.update!(recipient_names: { " Ann@Example.com " => " Ann Lee ", "same@example.com" => "SAME@EXAMPLE.COM", "blank@example.com" => "  " })
      assert_equal({ "ann@example.com" => "Ann Lee" }, @message.reload.recipient_names)

      @message.update!(recipient_names: { "same@example.com" => "same@example.com" })
      assert_nil @message.reload.recipient_names

      @message.update!(recipient_names: {})
      assert_nil @message.reload.recipient_names
    end

    test "recipient_names_hash reads stored names and inline formatted addresses case-insensitively" do
      @message.update!(cc_addresses: [ "Carol Ray <Carol@Example.com>", "bare@example.com" ].to_json)
      @message.update_column(:recipient_names, { "Ann@Example.com" => "Ann Lee", "carol@example.com" => "Carol R." })

      assert_equal({ "carol@example.com" => "Carol R.", "ann@example.com" => "Ann Lee" }, @message.reload.recipient_names_hash)
    end
  end
end
