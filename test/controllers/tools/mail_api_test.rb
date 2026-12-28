# frozen_string_literal: true

require "test_helper"

module Tools
  class MailApiTest < ActionDispatch::IntegrationTest
    # Stand-ins for the IMAP and SMTP services, so no test talks to a mail server.
    # Background jobs are only enqueued in tests, never performed.
    class FakeImap
      attr_reader :calls

      def initialize
        @calls = []
      end

      def delete_message(uid, folder:)
        @calls << [ :delete_message, uid, folder ]
      end

      def delete_draft(uid)
        @calls << [ :delete_draft, uid ]
      end

      def create_folder(name)
        @calls << [ :create_folder, name ]
        name
      end
    end

    class FakeSmtp
      attr_reader :sent
      attr_accessor :failure

      def initialize
        @sent = []
      end

      def send_email(**email)
        raise SmtpSendService::SendError, failure if failure

        @sent << email
        true
      end
    end

    setup do
      @user = users(:one)
      @headers = api_headers(@user)
      @tool = tools(:my_mail)
      @account = mails_accounts(:primary)

      @imap = FakeImap.new
      @smtp = FakeSmtp.new
      fake_service ImapSyncService, @imap
      fake_service SmtpSendService, @smtp
    end

    teardown do
      @faked_services&.each { |service| service.singleton_class.remove_method(:new) }
    end

    test "index lists a folder inside the inbox by the server's name or by its own" do
      @tool.mail_account.update!(folder_prefix: "INBOX.", synced_folders: %w[INBOX Sent INBOX.Receipts].to_json)
      mails_messages(:inbox_read).update!(folder: "INBOX.Receipts")

      [ "INBOX.Receipts", "Receipts" ].each do |folder|
        get tool_mails_path(@tool, folder: folder), headers: @headers

        assert_response :success
        assert_equal "INBOX.Receipts", response.parsed_body["folder"], folder
        assert_equal [ mails_messages(:inbox_read).subject ], response.parsed_body["conversations"].map { |conversation| conversation["subject"] }
      end
      assert_equal %w[INBOX.Receipts], response.parsed_body["custom_folders"]
    end

    test "index lists inbox conversations with counts and folders" do
      get tool_mails_path(@tool), headers: @headers

      assert_response :success
      body = response.parsed_body
      assert_equal @tool.id, body.dig("tool", "id")
      assert_equal "testuser@example.com", body.dig("account", "email_address")
      assert_equal "inbox", body["folder"]
      assert_equal [ 1, 1, 3 ], body.values_at("page", "total_pages", "total_count")
      assert_equal({ "inbox_unread" => 1, "drafts" => 1, "trash" => 1 }, body["counts"])
      assert_equal %w[inbox drafts starred sent archive trash], body["folders"]
      assert_equal %w[Archive Receipts], body["custom_folders"]
      assert_equal [ "Welcome to Dobase", "Your weekly report", "Important info" ], body["conversations"].map { |conversation| conversation["subject"] }

      welcome = body["conversations"].first
      message = mails_messages(:inbox_unread)
      assert_equal message.id, welcome["id"]
      assert_equal [ "Friendly Sender", "sender@example.com" ], welcome.values_at("from", "from_address")
      assert_equal [ false, false, false ], welcome.values_at("read", "starred", "draft")
      assert_equal [ 1, 1 ], welcome.values_at("messages_count", "unread_count")
      assert_equal tool_mail_url(@tool, message, folder: "inbox"), welcome["url"]
    end

    test "index sums up a conversation of several messages" do
      original = mails_messages(:inbox_unread)
      @tool.mail_account.messages.create!(message_id: "reply-1@example.com", thread_id: original.thread_id, folder: "INBOX",
        subject: "Re: Welcome to Dobase", from_name: "Colleague", from_address: "colleague@example.com",
        sent_at: 1.minute.from_now, read: true, starred: true, has_attachments: true)

      get tool_mails_path(@tool), headers: @headers

      welcome = response.parsed_body["conversations"].first
      assert_equal original.thread_id, welcome["thread_id"]
      assert_equal "Colleague", welcome["from"]
      assert_equal [ false, true, true ], welcome.values_at("read", "starred", "has_attachments")
      assert_equal [ 2, 1 ], welcome.values_at("messages_count", "unread_count")
      assert_equal [ "Colleague", "Friendly Sender" ], welcome["participants"]
      assert_equal 3, response.parsed_body["total_count"]
    end

    test "a message that is in two folders on the server is listed in both" do
      message = mails_messages(:inbox_unread)
      copy_of(message, folder: "Archive")

      get tool_mails_path(@tool), headers: @headers
      assert_includes response.parsed_body["conversations"].map { |conversation| conversation["subject"] }, "Welcome to Dobase"

      get tool_mails_path(@tool, folder: "Archive"), headers: @headers
      welcome = response.parsed_body["conversations"].find { |conversation| conversation["subject"] == "Welcome to Dobase" }
      assert_equal 1, welcome["messages_count"]
    end

    test "index pages through conversations, newest first" do
      31.times do |index|
        @tool.mail_account.messages.create!(message_id: "bulk-#{index}@example.com", folder: "INBOX", subject: "Bulk #{index}",
          from_address: "bulk@example.com", sent_at: (index + 1).days.ago)
      end

      get tool_mails_path(@tool, page: 2), headers: @headers

      body = response.parsed_body
      assert_equal [ 2, 2, 34 ], body.values_at("page", "total_pages", "total_count")
      assert_equal 4, body["conversations"].size
      assert_equal "Bulk 30", body["conversations"].last["subject"]
    end

    test "index filters by folder and search" do
      get tool_mails_path(@tool, folder: "sent"), headers: @headers
      assert_equal [ "Weekly report" ], response.parsed_body["conversations"].map { |conversation| conversation["subject"] }

      get tool_mails_path(@tool, folder: "drafts"), headers: @headers
      draft = response.parsed_body["conversations"].sole
      assert draft["draft"]
      assert_equal new_tool_mail_url(@tool, draft_id: mails_messages(:draft_message).id), draft["url"]

      mails_messages(:inbox_read).update!(folder: "Receipts")
      get tool_mails_path(@tool, folder: "Receipts"), headers: @headers
      assert_equal [ "Your weekly report" ], response.parsed_body["conversations"].map { |conversation| conversation["subject"] }

      get tool_mails_path(@tool, q: "welcome"), headers: @headers
      assert_equal [ "Welcome to Dobase" ], response.parsed_body["conversations"].map { |conversation| conversation["subject"] }
    end

    test "a search in a folder finds the mail in that folder only, archived mail too, read as it was read" do
      @account.update!(archive_folder: "Archive")
      archived = mails_messages(:inbox_unread)
      post tool_mail_archive_path(@tool, archived), headers: @headers
      assert_response :success
      # The sync found it in the server's archive folder, as it was there: unread
      @account.messages.create!(archived.attributes.except("id", "created_at", "updated_at").merge("folder" => "Archive", "uid" => 31, "archived" => false))
      # And it was read since
      post tool_mail_read_path(@tool, archived), headers: @headers

      get tool_mails_path(@tool, q: "welcome", in: "inbox"), headers: @headers
      assert_empty response.parsed_body["conversations"]

      get tool_mails_path(@tool, q: "welcome", in: "archive"), headers: @headers
      found = response.parsed_body["conversations"].sole
      assert_equal [ "archive", true, 0 ], found.values_at("folder", "read", "unread_count")

      # The folder's own list says the same
      get tool_mails_path(@tool, folder: "archive"), headers: @headers
      listed = response.parsed_body["conversations"].find { it["thread_id"] == archived.thread_id }
      assert_equal [ true, 0 ], listed.values_at("read", "unread_count")
    end

    test "a message that is unread in no copy of it counts as read in the list" do
      @account.update!(archive_folder: "Archive")
      read_here = mails_messages(:inbox_read)
      read_here.update!(archived: true)
      @account.messages.create!(read_here.attributes.except("id", "created_at", "updated_at").merge("folder" => "Archive", "uid" => 31, "archived" => false, "read" => false))

      get tool_mails_path(@tool, folder: "archive"), headers: @headers
      listed = response.parsed_body["conversations"].find { it["thread_id"] == read_here.thread_id }
      assert_equal [ true, 0 ], listed.values_at("read", "unread_count")
    end

    test "index pages through conversations" do
      30.times do |index|
        @account.messages.create!(message_id: "<bulk-#{index}@example.com>", subject: "Bulk #{index}", from_address: "bulk@example.com",
          folder: "INBOX", read: true, sent_at: 3.days.ago - index.minutes)
      end

      get tool_mails_path(@tool, page: 2), headers: @headers

      body = response.parsed_body
      assert_equal [ 2, 2, 33 ], body.values_at("page", "total_pages", "total_count")
      assert_equal [ "Bulk 27", "Bulk 28", "Bulk 29" ], body["conversations"].map { |conversation| conversation["subject"] }
    end

    test "index answers 404 when the tool has no mail account" do
      unconfigured = Tool.create!(name: "New Mail", tool_type: tool_types(:mail), owner: @user)

      get tool_mails_path(unconfigured), headers: @headers
      assert_response :not_found
      assert_equal "Mail account not configured", response.parsed_body["error"]

      get tool_mails_path(tools(:project_board)), headers: @headers
      assert_response :not_found
    end

    test "show returns the whole conversation, oldest first, without marking it read" do
      message = mails_messages(:inbox_unread)
      reply = @account.messages.create!(message_id: "<reply-001@example.com>", in_reply_to: message.message_id, folder: "Sent",
        subject: "Re: Welcome to Dobase", from_address: "testuser@example.com", from_name: "Test User",
        to_addresses: [ "sender@example.com" ].to_json, cc_addresses: [ "team@example.com" ].to_json,
        body_plain: "Thanks, glad to be here.", read: true, sent_at: 10.minutes.ago)

      get tool_mail_path(@tool, message), headers: @headers

      assert_response :success
      body = response.parsed_body
      assert_equal [ message.id, "thread-001", "Welcome to Dobase" ], body.values_at("id", "thread_id", "subject")
      assert_equal "testuser@example.com", body.dig("account", "email_address")
      assert_equal [ message.id, reply.id ], body["messages"].map { |each| each["id"] }

      first, second = body["messages"]
      assert_equal [ "Welcome to Dobase", "Friendly Sender", "sender@example.com" ], first.values_at("subject", "from_name", "from_address")
      assert_equal [ [ "testuser@example.com" ], [] ], first.values_at("to", "cc")
      assert_equal [ false, false, false, false, false ], first.values_at("read", "starred", "archived", "trashed", "draft")
      assert_equal [ "INBOX", "<msg-001@example.com>", nil ], first.values_at("folder", "message_id", "in_reply_to")
      assert_equal "Welcome to Dobase! We hope you enjoy the platform.", first["body"]
      assert_equal "<p>Welcome to Dobase! We hope you enjoy the platform.</p>", first["body_html"]
      assert_equal [ [], [] ], first.values_at("attachments", "calendar_invites")
      assert_equal tool_mail_url(@tool, message), first["url"]
      assert first["sent_at"].present?

      assert_equal [ [ "team@example.com" ], "<msg-001@example.com>", "Sent" ], second.values_at("cc", "in_reply_to", "folder")
      assert_nil second["body_html"]

      assert_not message.reload.read
      assert_no_enqueued_jobs
    end

    test "show lists a message that is in two folders once, the copy that was asked for" do
      message = mails_messages(:inbox_unread)
      copy = copy_of(message, folder: "Archive")

      get tool_mail_path(@tool, copy), headers: @headers

      assert_equal [ [ copy.id, "Archive" ] ], response.parsed_body["messages"].map { |each| each.values_at("id", "folder") }
    end

    test "show gives the text of HTML-only messages and lists attachments and calendar invites" do
      message = @account.messages.create!(message_id: "<html-only@example.com>", subject: "Launch sync", folder: "INBOX",
        from_address: "boss@example.com", body_html: "<style>p { color: red }</style><p>Hello <b>team</b>,</p><p>See you there.</p>",
        has_attachments: true, sent_at: 5.minutes.ago)
      attachment = message.attachments.create!(filename: "agenda.txt", content_type: "text/plain", file_size: 5)
      attachment.file.attach(io: StringIO.new("hello"), filename: "agenda.txt", content_type: "text/plain")
      message.calendar_invites.create!(uid: "launch-sync", method: "REQUEST", summary: "Launch sync", location: "Room 1", organizer_email: "boss@example.com",
        starts_at: 1.day.from_now, ends_at: 1.day.from_now + 1.hour, status: "pending")

      get tool_mail_path(@tool, message), headers: @headers

      shown = response.parsed_body["messages"].sole
      assert_equal "Hello team,\n\nSee you there.", shown["body"]
      assert_equal [ attachment.id, "agenda.txt", "text/plain", 5 ], shown["attachments"].sole.values_at("id", "filename", "content_type", "file_size")
      assert shown["attachments"].sole["download_url"].present?
      assert_equal [ "REQUEST", "Launch sync", "Room 1", "boss@example.com", "pending", false ],
        shown["calendar_invites"].sole.values_at("method", "summary", "location", "organizer_email", "status", "all_day")
    end

    test "show returns drafts as JSON" do
      draft = mails_messages(:draft_message)

      get tool_mail_path(@tool, draft), headers: @headers

      assert_response :success
      shown = response.parsed_body["messages"].sole
      assert shown["draft"]
      assert_equal new_tool_mail_url(@tool, draft_id: draft.id), shown["url"]
    end

    test "read and unread change the flag here and on the mail server" do
      message = mails_messages(:inbox_unread)

      post tool_mail_read_path(@tool, message), headers: @headers, as: :json
      assert_response :success
      assert response.parsed_body["read"]
      assert message.reload.read
      assert_enqueued_with job: ImapSyncJob, args: [ @account.id, "mark_as_read", 101, "INBOX" ]

      delete tool_mail_read_path(@tool, message), headers: @headers, as: :json
      assert_response :success
      assert_not response.parsed_body["read"]
      assert_enqueued_with job: ImapSyncJob, args: [ @account.id, "mark_as_unread", 101, "INBOX" ]
    end

    test "star and unstar change the flag here and on the mail server" do
      message = mails_messages(:inbox_read)

      post tool_mail_star_path(@tool, message), headers: @headers, as: :json
      assert_response :success
      assert response.parsed_body["starred"]
      assert_enqueued_with job: ImapSyncJob, args: [ @account.id, "set_starred", 102, "INBOX", true ]

      delete tool_mail_star_path(@tool, message), headers: @headers, as: :json
      assert_not response.parsed_body["starred"]
      assert_enqueued_with job: ImapSyncJob, args: [ @account.id, "set_starred", 102, "INBOX", false ]
    end

    test "archive and unarchive return the message" do
      message = mails_messages(:inbox_read)

      post tool_mail_archive_path(@tool, message), headers: @headers, as: :json
      assert_response :success
      assert response.parsed_body["archived"]
      assert_enqueued_with job: ImapSyncJob, args: [ @account.id, "mark_as_read", [ 102 ], "INBOX" ]

      delete tool_mail_archive_path(@tool, message), headers: @headers, as: :json
      assert_response :success
      assert_not response.parsed_body["archived"]
      assert_not message.reload.archived
    end

    test "trash moves the conversation to the server's trash, and restore brings it back" do
      @account.update!(synced_folders: %w[INBOX Sent Trash Receipts].to_json)
      message = mails_messages(:inbox_read)

      post tool_mail_trash_path(@tool, message), headers: @headers, as: :json

      assert_response :success
      assert_equal [ true, "Trash" ], response.parsed_body.values_at("trashed", "folder")
      assert_enqueued_with job: ImapSyncJob, args: [ @account.id, "move_to_folder", [ 102 ], "INBOX", "Trash" ]

      delete tool_mail_trash_path(@tool, message), headers: @headers, as: :json

      assert_response :success
      assert_equal [ false, "INBOX" ], response.parsed_body.values_at("trashed", "folder")
      assert_enqueued_with job: ImapSyncJob, args: [ @account.id, "move_to_folder_by_message_id", nil, "Trash", "INBOX", message.message_id ]
    end

    test "tokens can't trash mail on a server without a trash folder, where trashing deletes it" do
      message = mails_messages(:inbox_read)

      post tool_mail_trash_path(@tool, message), headers: @headers, as: :json

      assert_response :unprocessable_entity
      assert_match "no trash folder", response.parsed_body["error"]
      assert_not message.reload.trashed
      assert_no_enqueued_jobs only: ImapSyncJob
    end

    test "a discarded draft goes to the trash by itself, and is a draft again when it's restored" do
      @account.update!(synced_folders: %w[INBOX Sent Drafts Trash].to_json)
      original = mails_messages(:inbox_unread)
      draft = mails_messages(:draft_message)
      draft.update!(uid: 9, in_reply_to: original.message_id, thread_id: original.thread_id)

      post tool_mail_trash_path(@tool, draft), headers: @headers, as: :json

      assert_response :success
      assert_equal [ true, true, "Trash" ], response.parsed_body.values_at("draft", "trashed", "folder")
      assert_equal tool_mail_url(@tool, draft), response.parsed_body["url"]
      assert_enqueued_with job: ImapSyncJob, args: [ @account.id, "move_to_folder", [ 9 ], "Drafts", "Trash" ]
      assert_enqueued_jobs 1, only: ImapSyncJob
      # The mail it answers stays in the inbox
      assert_equal [ "INBOX", false ], [ original.reload.folder, original.trashed? ]

      get tool_mails_path(@tool, folder: "drafts"), headers: @headers
      assert_empty response.parsed_body["conversations"]
      get tool_mails_path(@tool, folder: "trash"), headers: @headers
      assert_includes response.parsed_body["conversations"].map { |conversation| conversation["id"] }, draft.id

      delete tool_mail_trash_path(@tool, draft), headers: @headers, as: :json

      assert_response :success
      assert_equal [ true, false, "Drafts" ], response.parsed_body.values_at("draft", "trashed", "folder")
      assert_equal new_tool_mail_url(@tool, draft_id: draft.id), response.parsed_body["url"]
      assert_enqueued_with job: ImapSyncJob, args: [ @account.id, "move_to_folder_by_message_id", nil, "Trash", "Drafts", draft.message_id ]
      assert_equal "INBOX", original.reload.folder
    end

    test "a draft moves by itself, without the conversation it answers" do
      original = mails_messages(:inbox_unread)
      draft = mails_messages(:draft_message)
      draft.update!(uid: 9, in_reply_to: original.message_id, thread_id: original.thread_id)

      post tool_mail_move_path(@tool, draft), params: { folder: "Receipts" }, headers: @headers, as: :json

      assert_response :success
      assert_equal "Receipts", draft.reload.folder
      assert_equal "INBOX", original.reload.folder
      assert_enqueued_jobs 1, only: ImapSyncJob
    end

    test "move puts the message in another folder" do
      message = mails_messages(:inbox_read)

      post tool_mail_move_path(@tool, message), params: { folder: "Receipts" }, headers: @headers, as: :json

      assert_response :success
      assert_equal "Receipts", response.parsed_body["folder"]
      assert_equal "Receipts", message.reload.folder
      assert_enqueued_with job: ImapSyncJob, args: [ @account.id, "move_to_folder", [ 102 ], "INBOX", "Receipts" ]
    end

    test "move to a folder that already has a copy of the message keeps one copy there" do
      message = mails_messages(:inbox_read)
      copy_of(message, folder: "Receipts")

      post tool_mail_move_path(@tool, message), params: { folder: "Receipts" }, headers: @headers, as: :json

      assert_response :success
      assert_equal [ message.id ], @account.messages.where(message_id: message.message_id, folder: "Receipts").pluck(:id)
    end

    test "move refuses a folder the account doesn't have" do
      [ "Receipts; DROP", "Projects" ].each do |folder|
        post tool_mail_move_path(@tool, mails_messages(:inbox_read)), params: { folder: folder }, headers: @headers, as: :json

        assert_response :unprocessable_entity
        assert_equal [ "Invalid folder name" ], response.parsed_body["errors"]
        assert_equal "INBOX", mails_messages(:inbox_read).reload.folder
      end
    end

    test "move takes a folder by the name the server has for it" do
      @account.update!(synced_folders: [ "INBOX", "Sent", "B&APw-ro" ].to_json)

      post tool_mail_move_path(@tool, mails_messages(:inbox_read)), params: { folder: "B&APw-ro" }, headers: @headers, as: :json

      assert_response :success
      assert_equal "B&APw-ro", response.parsed_body["folder"]
    end

    test "drafts can be created and partially updated" do
      post tool_mail_drafts_path(@tool), headers: @headers, as: :json, params: {
        to: "friend@example.com, boss@example.com", cc: "team@example.com", subject: "Re: Welcome to Dobase",
        body: "<p>Thanks <b>a lot</b></p><p>Fish &amp; chips?</p>", in_reply_to: "<msg-001@example.com>"
      }

      assert_response :created
      draft = response.parsed_body
      assert_equal [ true, "Drafts", "testuser@example.com" ], draft.values_at("draft", "folder", "from_address")
      assert_equal [ [ "friend@example.com", "boss@example.com" ], [ "team@example.com" ] ], draft.values_at("to", "cc")
      assert_equal [ "Re: Welcome to Dobase", "Thanks a lot\n\nFish & chips?", "<p>Thanks <b>a lot</b></p><p>Fish &amp; chips?</p>" ],
        draft.values_at("subject", "body", "body_html")
      assert_equal "<msg-001@example.com>", draft["in_reply_to"]
      assert_enqueued_with job: SyncDraftJob, args: [ draft["id"] ]
      assert_equal "thread-001", ::Mails::Message.find(draft["id"]).thread_id

      patch tool_mail_draft_path(@tool, draft["id"]), params: { subject: "Thanks!" }, headers: @headers, as: :json

      assert_response :success
      updated = response.parsed_body
      assert_equal "Thanks!", updated["subject"]
      assert_equal [ [ "friend@example.com", "boss@example.com" ], "<p>Thanks <b>a lot</b></p><p>Fish &amp; chips?</p>" ], updated.values_at("to", "body_html")
      assert_enqueued_jobs 2, only: SyncDraftJob
    end

    test "a reply draft says what it quotes, and the quote can be changed or left out" do
      original = mails_messages(:inbox_read)
      original.update!(body_html: "<p>Lunch?</p><p>The password is hunter2</p>")
      reply = { to: "reports@example.com", subject: "Re: Lunch", body: "<p>Sure</p>", in_reply_to: original.message_id, quoted_message_id: original.id }

      post tool_mail_drafts_path(@tool), headers: @headers, as: :json, params: reply

      assert_response :created
      draft = response.parsed_body
      assert_equal "<p>Sure</p>", draft["body_html"]
      assert_match %r{\A<p>On .* wrote:</p><blockquote type="cite"><p>Lunch\?</p><p>The password is hunter2</p></blockquote>\z}, draft["quote_html"]
      assert_match(/\AOn .* wrote:\n\n> Lunch\?\n>\n> The password is hunter2\z/, draft["quote"])

      patch tool_mail_draft_path(@tool, draft["id"]), headers: @headers, as: :json,
        params: { quote_html: draft["quote_html"].sub("<p>The password is hunter2</p>", "") }

      assert_response :success
      assert_no_match "hunter2", response.parsed_body["quote_html"]
      assert_match(/\AOn .* wrote:\n\n> Lunch\?\z/, response.parsed_body["quote"])

      # Changing something else leaves the quote as it was changed
      patch tool_mail_draft_path(@tool, draft["id"]), headers: @headers, as: :json, params: { subject: "Re: Lunch on Friday" }
      assert_no_match "hunter2", response.parsed_body["quote_html"]

      patch tool_mail_draft_path(@tool, draft["id"]), headers: @headers, as: :json, params: { quoted_message_id: nil }
      assert_equal [ nil, nil, nil ], response.parsed_body.values_at("quoted_message_id", "quote", "quote_html")

      # A draft that quotes nothing says so, and so does mail that isn't a draft
      get tool_mail_path(@tool, original), headers: @headers, as: :json
      assert_not response.parsed_body["messages"].first.key?("quote_html")
    end

    test "send quotes the mail as it was changed, also for a client that only names the draft" do
      original = mails_messages(:inbox_read)
      original.update!(body_html: "<p>Lunch?</p><p>The password is hunter2</p>")
      reply = { to: "reports@example.com", subject: "Re: Lunch", body: "<p>Sure</p>", in_reply_to: original.message_id, quoted_message_id: original.id }
      changed = %(<p>Ann wrote:</p><blockquote type="cite"><p>Lunch?</p></blockquote>)

      post tool_mails_path(@tool), headers: @headers, as: :json, params: reply.merge(quote_html: changed)

      assert_response :created
      assert_equal "<p>Sure</p>#{changed}", @smtp.sent.last[:body_html]
      assert_equal "Sure\n\nAnn wrote:\n\n> Lunch?", @smtp.sent.last[:body]

      # A draft whose quote was changed in the browser, sent by a client from before quotes could be changed
      draft = @account.new_draft(subject: "Re: Lunch", body_html: "<p>Sure</p>", in_reply_to: original.message_id, quoted_message: original, quote_html: changed)
      draft.save!
      post tool_mails_path(@tool), headers: @headers, as: :json, params: reply.merge(draft_id: draft.id)

      assert_response :created
      assert_equal "<p>Sure</p>#{changed}", @smtp.sent.last[:body_html]

      # Without a quote
      post tool_mails_path(@tool), headers: @headers, as: :json, params: reply.except(:quoted_message_id)
      assert_equal "<p>Sure</p>", @smtp.sent.last[:body_html]
      assert_no_match "hunter2", @smtp.sent.map { |email| email[:body_html] }.join
    end

    test "files are attached to a draft, next to the ones it has" do
      draft = mails_messages(:draft_message)
      upload = -> { fixture_file_upload("sample.png", "image/png") }

      post tool_mail_draft_attachments_path(@tool, draft), params: { files: [ upload.call ] }, headers: @headers

      assert_response :created
      shown = response.parsed_body["attachments"].sole
      assert_equal [ "sample.png", "image/png", file_fixture("sample.png").size ], shown.values_at("filename", "content_type", "file_size")
      assert shown["download_url"].present?
      assert draft.reload.has_attachments
      assert_equal file_fixture("sample.png").binread, draft.attachments.sole.file.download
      assert_enqueued_with job: SyncDraftJob, args: [ draft.id ]

      post tool_mail_draft_attachments_path(@tool, draft), params: { files: [ upload.call, upload.call ] }, headers: @headers

      assert_equal 3, response.parsed_body["attachments"].size

      # Changing its text keeps them
      patch tool_mail_draft_path(@tool, draft), params: { body: "<p>See attached.</p>" }, headers: @headers, as: :json

      assert_equal 3, response.parsed_body["attachments"].size
      assert_equal "<p>See attached.</p>", response.parsed_body["body_html"]
    end

    test "a draft sent with its attachments sends the attached files" do
      draft = mails_messages(:draft_message)
      post tool_mail_draft_attachments_path(@tool, draft), params: { files: [ fixture_file_upload("sample.png", "image/png") ] }, headers: @headers
      attachment = draft.attachments.sole
      blob = attachment.file.blob

      post tool_mails_path(@tool), headers: @headers, as: :json, params: {
        to: "recipient@example.com", subject: "Draft email", body: "<p>This is a draft message.</p>", draft_id: draft.id,
        forward_attachment_ids: [ attachment.id ]
      }

      assert_response :created
      assert_equal [ blob ], @smtp.sent.sole[:attachments]
    end

    test "attachments are refused without files, over 25 MB together, on mail that is no draft and for read-only tokens" do
      draft = mails_messages(:draft_message)

      post tool_mail_draft_attachments_path(@tool, draft), params: { files: [ "not a file" ] }, headers: @headers
      assert_response :unprocessable_entity
      assert_equal [ "No files to attach" ], response.parsed_body["errors"]

      draft.attachments.create!(filename: "big.zip", content_type: "application/zip", file_size: 25.megabytes)
      post tool_mail_draft_attachments_path(@tool, draft), params: { files: [ fixture_file_upload("sample.png", "image/png") ] }, headers: @headers
      assert_response :unprocessable_entity
      assert_equal [ "A draft's attachments can be 25 MB together" ], response.parsed_body["errors"]

      post tool_mail_draft_attachments_path(@tool, mails_messages(:inbox_read)), params: { files: [ fixture_file_upload("sample.png", "image/png") ] }, headers: @headers
      assert_response :not_found

      post tool_mail_draft_attachments_path(@tool, mails_messages(:draft_message)), params: { files: [ fixture_file_upload("sample.png", "image/png") ] },
        headers: api_headers(@user, permission: "read")
      assert_response :forbidden

      assert_equal 1, draft.attachments.count
      assert_no_enqueued_jobs only: SyncDraftJob
    end

    test "draft update only finds drafts" do
      patch tool_mail_draft_path(@tool, mails_messages(:inbox_read)), params: { subject: "Nope" }, headers: @headers, as: :json

      assert_response :not_found
      assert_equal "Your weekly report", mails_messages(:inbox_read).reload.subject
    end

    test "send delivers the email and returns the recipients" do
      post tool_mails_path(@tool), headers: @headers, as: :json, params: {
        to: "friend@example.com", cc: "team@example.com", bcc: "archive@example.com", subject: "Hello", body: "<p>Hi <b>there</b></p>"
      }

      assert_response :created
      assert_equal({ "to" => [ "friend@example.com" ], "cc" => [ "team@example.com" ], "bcc" => [ "archive@example.com" ], "subject" => "Hello" },
        response.parsed_body)

      email = @smtp.sent.sole
      assert_equal [ [ "friend@example.com" ], [ "team@example.com" ], [ "archive@example.com" ] ], email.values_at(:to, :cc, :bcc)
      assert_equal [ "Hello", "Hi there", "<p>Hi <b>there</b></p>" ], email.values_at(:subject, :body, :body_html)
      assert_nil email[:attachments]
      assert_nil email[:in_reply_to]
    end

    test "draft create, update and send convert markdown bodies to HTML" do
      post tool_mail_drafts_path(@tool), headers: @headers, as: :json, params: {
        to: "friend@example.com", subject: "Notes", body: "# Hello\n\n- **One**", body_format: "markdown"
      }
      assert_response :created
      draft = response.parsed_body
      assert_includes draft["body_html"], "<h1>Hello</h1>"
      assert_includes draft["body_html"], "<strong>One</strong>"

      patch tool_mail_draft_path(@tool, draft["id"]), headers: @headers, as: :json, params: {
        body: "Updated *body*", body_format: "markdown"
      }
      assert_response :success
      assert_includes response.parsed_body["body_html"], "<em>body</em>"

      post tool_mails_path(@tool), headers: @headers, as: :json, params: {
        to: "friend@example.com", subject: "MD Mail", body: "Hello **world**", body_format: "markdown"
      }
      assert_response :created
      assert_includes @smtp.sent.last[:body_html], "<strong>world</strong>"
    end

    test "send to nobody is refused" do
      post tool_mails_path(@tool), headers: @headers, as: :json, params: { to: "", subject: "Hello", body: "<p>Hi</p>" }

      assert_response :unprocessable_entity
      assert_equal [ "Add a recipient: To, Cc or Bcc is empty." ], response.parsed_body["errors"]
      assert_empty @smtp.sent
    end

    test "send replies to the message whose message_id is in_reply_to" do
      post tool_mails_path(@tool), headers: @headers, as: :json, params: {
        to: "reports@example.com", subject: "Re: Your weekly report", body: "<p>Thanks</p>", in_reply_to: mails_messages(:inbox_read).message_id
      }

      assert_response :created
      assert_equal mails_messages(:inbox_read).message_id, @smtp.sent.sole[:in_reply_to]
    end

    test "sending a draft deletes the draft, here and on the server" do
      draft = mails_messages(:draft_message)
      draft.update!(uid: 9)

      assert_enqueued_with(job: ImapSyncJob, args: [ @tool.mail_account.id, "delete_draft", 9, "Drafts", "<draft-001@local>" ]) do
        post tool_mails_path(@tool), headers: @headers, as: :json, params: {
          to: "recipient@example.com", subject: "Draft email", body: "<p>This is a draft message.</p>", draft_id: draft.id
        }
      end

      assert_response :created
      assert_equal 1, @smtp.sent.size
      assert_not ::Mails::Message.exists?(draft.id)
    end

    test "a draft that was sent already isn't sent a second time" do
      draft = mails_messages(:draft_message)
      params = { to: "recipient@example.com", subject: "Draft email", body: "<p>This is a draft message.</p>", draft_id: draft.id }
      post tool_mails_path(@tool), headers: @headers, as: :json, params: params
      assert_response :created

      post tool_mails_path(@tool), headers: @headers, as: :json, params: params

      assert_response :unprocessable_entity
      assert_equal [ "This draft was already sent or deleted elsewhere, so it wasn't sent again. Send it once more to send it as new mail." ], response.parsed_body["errors"]
      assert_equal 1, @smtp.sent.size
    end

    test "send refuses invalid addresses without sending anything" do
      post tool_mails_path(@tool), params: { to: "friend@example.com", bcc: "not-an-address", subject: "Hi", body: "<p>Hi</p>" },
        headers: @headers, as: :json

      assert_response :unprocessable_entity
      assert_equal [ "Invalid email address: not-an-address" ], response.parsed_body["errors"]
      assert_empty @smtp.sent
    end

    test "send reports SMTP failures" do
      @smtp.failure = "Failed to send email: 550 Mailbox unavailable"

      post tool_mails_path(@tool), params: { to: "friend@example.com", subject: "Hi", body: "<p>Hi</p>" }, headers: @headers, as: :json

      assert_response :unprocessable_entity
      assert_equal [ "Failed to send email: 550 Mailbox unavailable" ], response.parsed_body["errors"]
    end

    test "send forwards attachments from this account's own mail" do
      attachment = mails_messages(:inbox_unread).attachments.create!(filename: "report.txt", content_type: "text/plain", file_size: 5)
      attachment.file.attach(io: StringIO.new("hello"), filename: "report.txt", content_type: "text/plain")

      post tool_mails_path(@tool), headers: @headers, as: :json, params: {
        to: "friend@example.com", subject: "Fwd: Welcome", body: "<p>FYI</p>", forward_attachment_ids: [ attachment.id ]
      }

      assert_response :created
      assert_equal [ attachment.file.blob ], @smtp.sent.sole[:attachments]
    end

    test "a forward draft keeps the attachments of this account's own mail, sharing their files" do
      attachment = mails_messages(:inbox_unread).attachments.create!(filename: "report.txt", content_type: "text/plain", file_size: 5)
      attachment.file.attach(io: StringIO.new("hello"), filename: "report.txt", content_type: "text/plain")
      foreign = mails_messages(:other_inbox).attachments.create!(filename: "agenda.txt", content_type: "text/plain", file_size: 5)
      foreign.file.attach(io: StringIO.new("board"), filename: "agenda.txt", content_type: "text/plain")

      post tool_mail_drafts_path(@tool), headers: @headers, as: :json, params: {
        to: "friend@example.com", subject: "Fwd: Welcome", body: "<p>FYI</p>", forward_attachment_ids: [ attachment.id, foreign.id ]
      }

      assert_response :created
      shown = response.parsed_body["attachments"].sole
      assert_equal [ "report.txt", "text/plain", 5 ], shown.values_at("filename", "content_type", "file_size")
      assert shown["download_url"].present?
      draft = ::Mails::Message.find(response.parsed_body["id"])
      assert draft.has_attachments
      assert_equal attachment.file.blob, draft.attachments.sole.file.blob

      post tool_mails_path(@tool), headers: @headers, as: :json, params: {
        to: "friend@example.com", subject: "Fwd: Welcome", body: "<p>FYI</p>", draft_id: draft.id,
        forward_attachment_ids: [ draft.attachments.sole.id ]
      }

      assert_response :created
      assert_equal [ attachment.file.blob ], @smtp.sent.sole[:attachments]
      assert_not ::Mails::Message.exists?(draft.id)
      perform_enqueued_jobs only: ActiveStorage::PurgeJob
      assert_equal "hello", attachment.reload.file.download
    end

    test "the open mailbox's minute refresh syncs only the inbox" do
      post tool_sync_path(@tool, inbox: 1), headers: @headers, as: :json

      assert_response :success
      assert_enqueued_with job: SyncInboxJob, args: [ @account.id ]
      assert_no_enqueued_jobs only: SyncEmailsJob
    end

    test "sync starts a sync and reports its status" do
      post tool_sync_path(@tool), headers: @headers, as: :json

      assert_response :success
      assert_equal "syncing", response.parsed_body["status"]
      assert_enqueued_with job: SyncEmailsJob, args: [ @account.id ]

      get tool_sync_path(@tool), headers: @headers
      assert_equal "syncing", response.parsed_body["status"]
      assert response.parsed_body["last_synced_at"].present?
    end

    test "contacts match saved contacts and senders" do
      @account.record_contact("frida@example.com", "Frida")

      get tool_mails_contacts_path(@tool, q: "fri"), headers: @headers

      assert_response :success
      assert_equal [ "frida@example.com", "sender@example.com" ], response.parsed_body.map { |contact| contact["email_address"] }
    end

    test "read-only tokens can read mail but not change or send it" do
      headers = api_headers(@user, permission: "read")
      message = mails_messages(:inbox_unread)

      get tool_mails_path(@tool), headers: headers
      assert_response :success
      get tool_mail_path(@tool, message), headers: headers
      assert_response :success

      post tool_mail_read_path(@tool, message), headers: headers, as: :json
      assert_response :forbidden
      assert_equal "This access token is read-only", response.parsed_body["error"]

      post tool_mails_path(@tool), params: { to: "friend@example.com", subject: "Hi", body: "<p>Hi</p>" }, headers: headers, as: :json
      assert_response :forbidden

      post tool_mail_drafts_path(@tool), params: { subject: "Hi" }, headers: headers, as: :json
      assert_response :forbidden

      assert_not message.reload.read
      assert_empty @smtp.sent
    end

    test "tokens can't delete mail for good, empty the trash, bulk delete, compose in the browser or touch the account" do
      trashed = mails_messages(:trashed_message)

      delete tool_mail_path(@tool, trashed), headers: @headers, as: :json
      assert_response :forbidden
      assert_equal "This action isn't available to access tokens", response.parsed_body["error"]

      delete tool_empty_trash_path(@tool), headers: @headers, as: :json
      assert_response :forbidden

      post tool_bulk_path(@tool), params: { message_ids: [ trashed.id ], action_type: "delete" }, headers: @headers, as: :json
      assert_response :forbidden

      get new_tool_mail_path(@tool), headers: @headers
      assert_response :forbidden

      get new_tool_mails_account_path(@tool), headers: @headers
      assert_response :forbidden

      post tool_mails_account_path(@tool), params: { mails_account: { imap_host: "imap.evil.example" } }, headers: @headers, as: :json
      assert_response :forbidden

      patch tool_mails_account_path(@tool), params: { mails_account: { imap_host: "imap.evil.example" } }, headers: @headers, as: :json
      assert_response :forbidden

      assert ::Mails::Message.exists?(trashed.id)
      assert_equal "imap.example.com", @account.reload.imap_host
      assert_empty @imap.calls
    end

    test "mail from another tool is not found" do
      other = Tool.create!(name: "Other Mail", tool_type: tool_types(:mail), owner: @user)
      other.create_mail_account!(email_address: "other@example.com", imap_host: "imap.example.com", smtp_host: "smtp.example.com",
        username: "other@example.com", password: "secret", smtp_auth: "plain")
      message = mails_messages(:inbox_unread)

      get tool_mail_path(other, message), headers: @headers
      assert_response :not_found

      post tool_mail_star_path(other, message), headers: @headers, as: :json
      assert_response :not_found

      patch tool_mail_draft_path(other, mails_messages(:draft_message)), params: { subject: "Nope" }, headers: @headers, as: :json
      assert_response :not_found

      post tool_mail_draft_attachments_path(other, mails_messages(:draft_message)), params: { files: [ fixture_file_upload("sample.png", "image/png") ] }, headers: @headers
      assert_response :not_found
      assert_empty mails_messages(:draft_message).attachments

      post tool_mail_trash_path(other, message), headers: @headers, as: :json
      assert_response :not_found

      # A draft from another tool is no draft of this one: nothing is sent, and the draft is left alone
      post tool_mails_path(other), params: { to: "friend@example.com", subject: "Hi", body: "<p>Hi</p>", draft_id: mails_messages(:draft_message).id },
        headers: @headers, as: :json
      assert_response :unprocessable_entity
      assert_empty @smtp.sent
      assert ::Mails::Message.exists?(mails_messages(:draft_message).id)

      assert_not message.reload.starred
      assert_not message.trashed
      assert_empty @imap.calls
    end

    test "folders can be created via token" do
      post tool_folder_path(@tool), params: { folder_name: "Clients" }, headers: @headers, as: :json
      assert_response :created
      assert_equal({ "folder" => "Clients", "name" => "Clients" }, response.parsed_body)
      assert_includes @imap.calls, [ :create_folder, "Clients" ]

      post tool_folder_path(@tool), params: { folder_name: "Bad;Name" }, headers: @headers, as: :json
      assert_response :unprocessable_entity
      assert_equal [ "Invalid folder name" ], response.parsed_body["errors"]
    end

    test "bulk actions work via token for reversible actions and refuse permanent delete" do
      @account.update!(synced_folders: %w[INBOX Sent Receipts Junk Trash].to_json)
      msg1 = mails_messages(:inbox_unread)
      msg2 = mails_messages(:inbox_read)

      post tool_bulk_path(@tool), params: { message_ids: [ msg1.id, msg2.id ], action_type: "archive" }, headers: @headers, as: :json
      assert_response :success
      assert_equal({ "action" => "archive", "count" => 2 }, response.parsed_body)
      assert msg1.reload.archived
      assert msg2.reload.archived

      post tool_bulk_path(@tool), params: { message_ids: [ msg1.id, msg2.id ], action_type: "unarchive" }, headers: @headers, as: :json
      assert_response :success
      assert_equal 2, response.parsed_body["count"]
      assert_not msg1.reload.archived
      assert_not msg2.reload.archived

      post tool_bulk_path(@tool), params: { message_ids: [ msg1.id ], action_type: "star" }, headers: @headers, as: :json
      assert_response :success
      assert msg1.reload.starred

      post tool_bulk_path(@tool), params: { message_ids: [ msg1.id ], action_type: "unstar" }, headers: @headers, as: :json
      assert_response :success
      assert_not msg1.reload.starred

      post tool_bulk_path(@tool), params: { message_ids: [ msg1.id, msg2.id ], action_type: "move_to_folder", target_folder: "Receipts" }, headers: @headers, as: :json
      assert_response :success
      assert_equal({ "action" => "move_to_folder", "count" => 2, "folder" => "Receipts" }, response.parsed_body)
      assert_equal %w[Receipts Receipts], [ msg1.reload.folder, msg2.reload.folder ]

      post tool_bulk_path(@tool), params: { message_ids: [ msg1.id ], action_type: "move_to_folder", target_folder: "Nowhere" }, headers: @headers, as: :json
      assert_response :unprocessable_entity

      post tool_bulk_path(@tool), params: { message_ids: [ msg1.id ], action_type: "bogus" }, headers: @headers, as: :json
      assert_response :unprocessable_entity

      post tool_bulk_path(@tool), params: { message_ids: [ msg1.id ], action_type: "delete" }, headers: @headers, as: :json
      assert_response :forbidden
    end

    test "bulk actions return 404 naming missing ids before doing anything" do
      msg1 = mails_messages(:inbox_unread)
      foreign = mails_messages(:other_inbox)
      missing_id = ::Mails::Message.maximum(:id) + 500

      assert_no_enqueued_jobs do
        post tool_bulk_path(@tool), params: { message_ids: [ msg1.id, foreign.id ], action_type: "archive" }, headers: @headers, as: :json
      end
      assert_response :not_found
      assert_includes response.parsed_body["error"], foreign.id.to_s
      assert_not msg1.reload.archived
      assert_not foreign.reload.archived

      assert_no_enqueued_jobs do
        post tool_bulk_path(@tool), params: { message_ids: [ msg1.id, foreign.id, missing_id ], action_type: "archive" }, headers: @headers, as: :json
      end
      assert_response :not_found
      assert_includes response.parsed_body["error"], foreign.id.to_s
      assert_includes response.parsed_body["error"], missing_id.to_s
      assert_not msg1.reload.archived
    end

    test "bulk trash via token requires a server trash folder" do
      @account.update!(synced_folders: %w[INBOX Sent].to_json)
      msg = mails_messages(:inbox_unread)

      post tool_bulk_path(@tool), params: { message_ids: [ msg.id ], action_type: "trash" }, headers: @headers, as: :json
      assert_response :unprocessable_entity
      assert_match "no trash folder", response.parsed_body["error"]
      assert_not msg.reload.trashed
    end

    test "bulk select_all queues a background job via token, keeps access_token for events, and keeps safety checks" do
      @account.update!(synced_folders: %w[INBOX Sent Receipts].to_json)

      assert_enqueued_jobs 1, only: MailBulkActionJob do
        post tool_bulk_path(@tool), params: { select_all: true, folder: "inbox", action_type: "archive" }, headers: @headers, as: :json
      end
      assert_response :accepted
      assert_equal({ "action" => "archive", "count" => 3, "queued" => true }, response.parsed_body)

      perform_enqueued_jobs only: MailBulkActionJob
      event = Event.where(tool: @tool, kind: "mail.archived").order(:id).last
      assert_not_nil event.access_token_id
      assert_equal "Test token", event.via

      assert_no_enqueued_jobs only: MailBulkActionJob do
        post tool_bulk_path(@tool), params: { select_all: true, folder: "trash", action_type: "delete" }, headers: @headers, as: :json
      end
      assert_response :forbidden

      assert_no_enqueued_jobs only: MailBulkActionJob do
        post tool_bulk_path(@tool), params: { select_all: true, folder: "inbox", action_type: "trash" }, headers: @headers, as: :json
      end
      assert_response :unprocessable_entity

      assert_no_enqueued_jobs only: MailBulkActionJob do
        post tool_bulk_path(@tool), params: { select_all: true, folder: "all", action_type: "archive" }, headers: @headers, as: :json
      end
      assert_response :unprocessable_entity
    end

    test "tools without a mail account answer 404" do
      unconnected = Tool.create!(name: "Not connected", tool_type: tool_types(:mail), owner: users(:one))
      message = mails_messages(:inbox_unread)

      post tool_folder_path(unconnected), params: { folder_name: "Clients" }, headers: @headers, as: :json
      assert_response :not_found
      assert_equal "Mail account not configured", response.parsed_body["error"]

      post tool_bulk_path(unconnected), params: { message_ids: [ message.id ], action_type: "archive" }, headers: @headers, as: :json
      assert_response :not_found
      assert_equal "Mail account not configured", response.parsed_body["error"]

      post tool_mail_read_path(unconnected, message), headers: @headers, as: :json
      assert_response :not_found

      post tool_mail_move_path(unconnected, message), params: { folder: "Receipts" }, headers: @headers, as: :json
      assert_response :not_found

      post tool_mail_drafts_path(unconnected), params: { subject: "Hi" }, headers: @headers, as: :json
      assert_response :not_found
      assert_equal "Mail account not configured", response.parsed_body["error"]

      post tool_mail_draft_attachments_path(unconnected, mails_messages(:draft_message)), params: { files: [ fixture_file_upload("sample.png", "image/png") ] }, headers: @headers
      assert_response :not_found
      assert_equal "Mail account not configured", response.parsed_body["error"]

      post tool_mails_path(unconnected), params: { to: "friend@example.com", subject: "Hi", body: "<p>Hi</p>" }, headers: @headers, as: :json
      assert_response :not_found

      post tool_sync_path(unconnected), headers: @headers, as: :json
      assert_response :not_found

      get tool_mails_contacts_path(unconnected, q: "friend"), headers: @headers
      assert_response :not_found

      assert_empty @smtp.sent
      assert_not message.reload.read
    end

    test "another kind of tool answers 404 at mail URLs" do
      get tool_mails_path(tools(:project_board)), headers: @headers
      assert_response :not_found
      assert_equal "Not found", response.parsed_body["error"]
    end

    test "mail in tools the user can't access is forbidden" do
      headers = api_headers(users(:two))

      get tool_mails_path(@tool), headers: headers
      assert_response :forbidden

      post tool_mail_read_path(@tool, mails_messages(:inbox_unread)), headers: headers, as: :json
      assert_response :forbidden

      post tool_mails_path(@tool), params: { to: "friend@example.com", subject: "Hi", body: "<p>Hi</p>" }, headers: headers, as: :json
      assert_response :forbidden
      assert_empty @smtp.sent
    end

    private
      def copy_of(message, folder:)
        @account.messages.create!(message.attributes.except("id", "uid", "created_at", "updated_at").merge("folder" => folder, "uid" => 900))
      end

    def fake_service(service, fake)
      service.singleton_class.define_method(:new) { |*| fake }
      (@faked_services ||= []) << service
    end
  end
end
