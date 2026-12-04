# frozen_string_literal: true

require "test_helper"

module Mails
  class SearchQueryTest < ActiveSupport::TestCase
    setup do
      @account = mails_accounts(:primary)
      @stripe_invoice = @account.messages.create!(
        message_id: "<stripe-inv@example.com>",
        folder: "Receipts",
        subject: "March invoice",
        from_name: "Stripe Billing",
        from_address: "billing@stripe.com",
        to_addresses: [ "finance@example.com" ].to_json,
        cc_addresses: [ "carol@example.com" ].to_json,
        recipient_names: { "carol@example.com" => "Carol Vance" },
        body_plain: "Your March invoice is ready.",
        has_attachments: true,
        read: false,
        starred: true,
        sent_at: Time.zone.local(2026, 3, 15, 10, 0, 0)
      )
      @stripe_note = @account.messages.create!(
        message_id: "<stripe-note@example.com>",
        folder: "INBOX",
        subject: "Account update",
        from_name: "Stripe Support",
        from_address: "support@stripe.com",
        to_addresses: [ "testuser@example.com" ].to_json,
        body_plain: "No attachment here.",
        has_attachments: false,
        read: true,
        starred: false,
        sent_at: Time.zone.local(2026, 4, 2, 9, 0, 0)
      )
      @other_invoice = @account.messages.create!(
        message_id: "<other-inv@example.com>",
        folder: "Receipts",
        subject: "April invoice",
        from_name: "Ann Lee",
        from_address: "ann@supplier.example",
        to_addresses: [ "books@example.com" ].to_json,
        body_plain: "Invoice for April.",
        has_attachments: true,
        read: true,
        starred: false,
        sent_at: Time.zone.local(2026, 2, 10, 14, 0, 0)
      )
    end

    def found(query)
      @account.messages.search(query).pluck(:id)
    end

    test "from: matches sender address and name, including quoted phrases" do
      assert_equal [ @stripe_invoice.id, @stripe_note.id ].sort, found("from:stripe").sort
      assert_equal [ @stripe_invoice.id ], found("from:stripe invoice")
      assert_equal [ @other_invoice.id ], found('from:"Ann Lee"')
      assert_equal [ @stripe_invoice.id ], found('FROM:"Stripe Billing"')
    end

    test "from: escapes SQL LIKE wildcards" do
      underscore = @account.messages.create!(
        message_id: "<under@example.com>",
        folder: "INBOX",
        subject: "Test",
        from_address: "a_b@example.com",
        sent_at: Time.current
      )
      @account.messages.create!(
        message_id: "<axb@example.com>",
        folder: "INBOX",
        subject: "Test 2",
        from_address: "axb@example.com",
        sent_at: Time.current
      )

      assert_equal [ underscore.id ], found("from:a_b@example.com")
      assert_empty found("from:%")
    end

    test "to: matches to, cc, bcc and recipient names" do
      assert_equal [ @stripe_invoice.id ], found("to:finance@example.com")
      assert_equal [ @stripe_invoice.id ], found("to:carol@example.com")
      assert_equal [ @stripe_invoice.id ], found('to:"Carol Vance"')
      assert_equal [ @other_invoice.id ], found("to:books")
    end

    test "has:attachment, is:unread, is:read and is:starred filter messages" do
      assert_equal [ @stripe_invoice.id, @other_invoice.id ].sort, found("has:attachment").sort
      assert_equal [ @stripe_invoice.id, @other_invoice.id ].sort, found("has:attachments").sort
      assert_includes found("is:unread"), @stripe_invoice.id
      refute_includes found("is:unread"), @stripe_note.id
      assert_includes found("is:read"), @stripe_note.id
      refute_includes found("is:read"), @stripe_invoice.id
      assert_includes found("is:starred"), @stripe_invoice.id
      refute_includes found("is:starred"), @stripe_note.id
      assert_equal [ @stripe_invoice.id ], found("from:stripe has:attachment is:unread is:starred")
    end

    test "before: and after: filter by date in viewer time zone" do
      assert_equal [ @stripe_invoice.id ], found("after:2026-03-01 before:2026-04-01")
      assert_equal [ @stripe_invoice.id ], found("after:2026/03/15 before:2026/03/16")
      assert_equal [ @stripe_invoice.id ], found("after:2026-03 before:2026-04")
      assert_equal [ @other_invoice.id ], found("before:2026-03-01")
      assert_equal [ @stripe_note.id ], found("from:stripe after:2026-04-01")
    end

    test "quoted operators and unrecognized operators stay FTS text" do
      parsed = SearchQuery.parse('"from:stripe" unknown:value before:notadate is:bogus')
      assert_not parsed.filters?
      assert parsed.text?
    end

    test "operator-only query has filters and no FTS text" do
      parsed = SearchQuery.parse("from:stripe has:attachment")
      assert parsed.filters?
      assert_not parsed.text?
      assert parsed.present?
    end

    test "from_params merges structured filters with q" do
      parsed = SearchQuery.from_params(q: "invoice", from: "stripe", has_attachment: "true", unread: "1", after: "2026-03-01", before: "2026-04-01")
      assert_equal [ @stripe_invoice.id ], found(parsed)
      assert_includes parsed.raw, "from:stripe"
      assert_includes parsed.raw, "has:attachment"
      assert_includes parsed.raw, "is:unread"

      read_only = SearchQuery.from_params(from: "stripe", read: "true")
      assert_equal [ @stripe_note.id ], found(read_only)
      assert_includes read_only.raw, "is:read"
    end

    test "from: and to: match non-ASCII names case-insensitively" do
      unicode_msg = @account.messages.create!(
        message_id: "<unicode@example.com>",
        folder: "INBOX",
        subject: "Bonjour",
        from_name: "Élodie Müller",
        from_address: "elodie@example.com",
        to_addresses: [ "ozgur@example.com" ].to_json,
        recipient_names: { "ozgur@example.com" => "Özgür Şahin" },
        sent_at: Time.current
      )

      assert_equal [ unicode_msg.id ], found('from:"élodie"')
      assert_equal [ unicode_msg.id ], found('from:"ÉLODIE"')
      assert_equal [ unicode_msg.id ], found('from:"müller"')
      assert_equal [ unicode_msg.id ], found('from:"MÜLLER"')
      assert_equal [ unicode_msg.id ], found('to:"özgür"')
      assert_equal [ unicode_msg.id ], found('to:"ÖZGÜR"')
      assert_equal [ unicode_msg.id ], found('to:"şahin"')
    end

    test "empty or punctuation-only query returns none" do
      assert_empty found("")
      assert_empty found("   ")
      assert_empty found("***")
    end
  end
end
