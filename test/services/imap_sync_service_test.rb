# frozen_string_literal: true

require "test_helper"

class ImapSyncServiceTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper
  setup do
    @account = mails_accounts(:primary)
    @service = ImapSyncService.new(@account)
  end

  # --- Reconciliation ---------------------------------------------------------
  # Locks in the documented invariant: ImapSyncService reconciles INBOX/Sent
  # against the server's UID list, but skips trashed/archived/draft rows and
  # rows without a uid. These are kept locally on purpose so they remain
  # visible in their respective views.

  test "destroys local INBOX messages no longer present on the server" do
    assert_difference -> { reconcilable_inbox_ids.count }, -2 do
      reconcile("INBOX", [ 101 ])
    end

    assert ::Mails::Message.exists?(uid: 101, folder: "INBOX")
    refute ::Mails::Message.exists?(uid: 102, folder: "INBOX")
    refute ::Mails::Message.exists?(uid: 103, folder: "INBOX")
  end

  test "keeps trashed messages even when missing from the server" do
    trashed = mails_messages(:trashed_message)
    assert_equal "INBOX", trashed.folder
    assert trashed.trashed?

    reconcile("INBOX", [])

    assert ::Mails::Message.exists?(trashed.id)
  end

  test "keeps archived messages even when missing from the server" do
    archived = mails_messages(:archived_message)
    assert archived.archived?

    reconcile("INBOX", [])

    assert ::Mails::Message.exists?(archived.id)
  end

  test "keeps draft messages even when missing from the server" do
    draft = mails_messages(:draft_message)
    assert draft.draft?

    reconcile("INBOX", [])

    assert ::Mails::Message.exists?(draft.id)
  end

  test "keeps messages without a uid during reconciliation" do
    pending = @account.messages.create!(
      message_id: "<pending@local>",
      folder: "INBOX",
      from_address: "x@example.com",
      to_addresses: "[]",
      sent_at: Time.current
    )

    reconcile("INBOX", [])

    assert ::Mails::Message.exists?(pending.id)
  end

  test "destroys every reconcilable row when the server is empty" do
    assert_difference -> { reconcilable_inbox_ids.count }, -3 do
      reconcile("INBOX", [])
    end
  end

  test "only affects the named folder" do
    sent_id = mails_messages(:sent_message).id

    reconcile("INBOX", [])

    assert ::Mails::Message.exists?(sent_id), "Sent message should not be touched by INBOX reconciliation"
  end

  # --- Calendar invites -------------------------------------------------------
  # save_email has already stored the email by the time invites are detected,
  # so a broken invite must not raise and abort the rest of the batch.

  test "an invite that fails to load does not raise out of the sync" do
    email = mails_messages(:inbox_unread)
    attachment = email.attachments.create!(filename: "invite.ics", content_type: "text/calendar")
    attachment.file.attach(io: StringIO.new("BEGIN:VCALENDAR"), filename: "invite.ics", content_type: "text/calendar")
    attachment.file.blob.service.delete(attachment.file.blob.key)

    assert_nothing_raised { incoming_message.send(:detect_calendar_invite, email) }
    assert_empty email.calendar_invites
  end

  # --- Sent folder detection --------------------------------------------------

  test "the sent folder is found by a name servers commonly use" do
    assert_equal "Sent", special_folder("Sent", %w[INBOX Sent Trash])
    assert_equal "[Gmail]/Sent Mail", special_folder("Sent", [ "INBOX", "[Gmail]/Sent Mail" ])
    assert_equal "INBOX.Sent", special_folder("Sent", %w[INBOX INBOX.Sent INBOX.Trash])
    assert_nil special_folder("Sent", %w[INBOX Trash])
  end

  test "the drafts folder is found by a name servers commonly use" do
    assert_equal "[Gmail]/Drafts", special_folder("Drafts", [ "INBOX", "[Gmail]/Drafts" ])
    assert_equal "INBOX.Drafts", special_folder("Drafts", %w[INBOX INBOX.Drafts])
    assert_nil special_folder("Drafts", %w[INBOX Trash])
  end

  test "a folder the server marks with a SPECIAL-USE attribute comes before names" do
    folders = [ "INBOX", "Drafts", "Sent", [ "[Gmail]/Concepten", :Drafts ], [ "[Gmail]/Verzonden berichten", :Sent ] ]

    assert_equal "[Gmail]/Concepten", special_folder("Drafts", folders)
    assert_equal "[Gmail]/Verzonden berichten", special_folder("Sent", folders)
    assert_nil special_folder("Receipts", folders)
  end

  # Sent mail is stored in "Sent", which isn't the sent folder's name on Gmail, iCloud or Office 365

  test "changes to sent mail happen in the server's sent folder" do
    server = FakeImapServer.new(folders: [ "INBOX", "[Gmail]/Sent Mail", "Receipts" ])

    connect_to_imap(server) do
      @service.mark_as_read(104, folder: "Sent")
      @service.mark_as_unread(104, folder: "Sent")
      @service.set_starred(104, true, folder: "Sent")
      @service.delete_message(104, folder: "Sent")
    end

    assert_equal [ "[Gmail]/Sent Mail" ] * 4, server.selected
    assert_equal [ [ 104, "+FLAGS", [ :Seen ] ], [ 104, "-FLAGS", [ :Seen ] ], [ 104, "+FLAGS", [ :Flagged ] ], [ 104, "+FLAGS", [ :Deleted ] ] ], server.stored
  end

  test "moving mail to and from the sent folder uses the server's name, listing folders once per move" do
    server = FakeImapServer.new(folders: [ "INBOX", "Sent Items" ])

    connect_to_imap(server) do
      @service.move_to_folder(104, source_folder: "Sent", destination_folder: "INBOX")
      @service.move_to_folder(7, source_folder: "INBOX", destination_folder: "Sent")
    end

    assert_equal [ "Sent Items", "INBOX" ], server.selected
    assert_equal [ [ 104, "INBOX" ], [ 7, "Sent Items" ] ], server.copied
    assert_equal 2, server.lists
  end

  test "other folders are used by their own name, without listing folders" do
    server = FakeImapServer.new(folders: [ "INBOX", "Sent Messages", "Receipts" ])

    connect_to_imap(server) do
      @service.mark_as_read(101, folder: "INBOX")
      @service.move_to_folder(101, source_folder: "INBOX", destination_folder: "Receipts")
    end

    assert_equal [ "INBOX", "INBOX" ], server.selected
    assert_equal [ [ 101, "Receipts" ] ], server.copied
    assert_equal 0, server.lists
  end

  test "a server without a known sent folder gets the name Sent" do
    server = FakeImapServer.new(folders: [ "INBOX", "Outbox" ])

    connect_to_imap(server) { @service.mark_as_read(104, folder: "Sent") }

    assert_equal [ "Sent" ], server.selected
  end

  # Drafts are stored in "Drafts", which is "[Gmail]/Drafts" on Gmail and "INBOX.Drafts" on Cyrus-style servers

  test "deleting a draft happens in the server's drafts folder" do
    server = FakeImapServer.new(folders: [ "INBOX", [ "[Gmail]/Drafts", :Drafts ] ])

    connect_to_imap(server) do
      @service.delete_message(55, folder: "Drafts")
      @service.delete_draft(56)
      @service.delete_draft(nil)
    end

    assert_equal [ "[Gmail]/Drafts" ] * 2, server.selected
    assert_equal [ 55, 56 ], server.expunged
  end

  test "a draft is saved in the server's drafts folder" do
    draft = mails_messages(:draft_message)
    server = FakeImapServer.new(folders: [ "INBOX", "INBOX.Drafts" ], message_ids: { [ "INBOX.Drafts", draft.message_id ] => [ 9 ] })

    log = StringIO.new
    Rails.logger.broadcast_to(logger = ActiveSupport::Logger.new(log))
    connect_to_imap(server) { @service.save_draft(draft) }

    assert_equal [ [ "INBOX.Drafts", [ :Draft, :Seen ] ] ], server.appended
    assert_equal 9, draft.uid
    assert_not draft.changed?
    assert_equal 9, draft.reload.uid
    assert_not_includes log.string, "Failed to save draft"
  ensure
    Rails.logger.stop_broadcasting_to(logger)
  end

  test "a draft is saved with its attachments, next to its text and HTML" do
    draft = mails_messages(:draft_message)
    attachment = draft.attachments.create!(filename: "report.txt", content_type: "text/plain", file_size: 5)
    attachment.file.attach(io: StringIO.new("hello"), filename: "report.txt", content_type: "text/plain")

    raw = Mail.new(@service.send(:build_raw_email, draft.reload))

    assert raw.multipart?
    assert_equal [ "multipart/alternative", "text/plain" ], raw.parts.map(&:mime_type)
    assert_equal [ "report.txt" ], raw.attachments.map(&:filename)
    assert_equal "hello", raw.attachments.sole.decoded
    assert_equal %(<p style="margin:0 0 1em 0">This is a draft message.</p>), raw.html_part.decoded
  end

  test "a draft on the server has its quote, so other mail programs show all of it" do
    original = mails_messages(:inbox_read)
    original.update!(body_html: %(<p>Lunch?</p><img src="cid:logo@example.com">))
    logo = original.attachments.create!(filename: "logo.png", content_type: "image/png", file_size: 3, content_id: "logo@example.com")
    logo.file.attach(io: StringIO.new("PNG"), filename: "logo.png", content_type: "image/png")
    draft = mails_messages(:draft_message)
    draft.update!(quoted_message: original, in_reply_to: original.message_id)

    raw = Mail.new(@service.send(:build_raw_email, draft))

    assert_match %r{This is a draft message\.</p><p[^>]*>On .*wrote:</p><blockquote[^>]*><p[^>]*>Lunch\?</p><img src="cid:quote-#{logo.id}@dobase">}, raw.html_part.decoded
    assert_equal [ "<quote-#{logo.id}@dobase>" ], raw.attachments.map(&:content_id)
    assert_match "> Lunch?", raw.text_part.decoded
  end

  test "a draft on the server has its quote as it was changed, without the pictures taken out of it" do
    original = mails_messages(:inbox_read)
    original.update!(body_html: %(<p>Lunch?</p><p>The password is hunter2</p><img src="cid:logo@example.com">))
    logo = original.attachments.create!(filename: "logo.png", content_type: "image/png", file_size: 3, content_id: "logo@example.com")
    logo.file.attach(io: StringIO.new("PNG"), filename: "logo.png", content_type: "image/png")
    draft = mails_messages(:draft_message)
    draft.update!(quoted_message: original, in_reply_to: original.message_id, quote_html: %(<p>Ann wrote:</p><blockquote type="cite"><p>Lunch?</p></blockquote>))

    raw = Mail.new(@service.send(:build_raw_email, draft))

    assert_match %r{This is a draft message\.</p><p[^>]*>Ann wrote:</p><blockquote[^>]*><p[^>]*>Lunch\?</p></blockquote>\z}, raw.html_part.decoded
    assert_empty raw.attachments
    assert_equal "This is a draft message.\n\nAnn wrote:\n\n> Lunch?", raw.text_part.decoded
  end

  test "the server's sent, drafts and junk folders are listed as Sent, Drafts and Junk" do
    server = FakeImapServer.new(folders: [ "INBOX", "Receipts", [ "[Gmail]/Sent Mail", :Sent ], "[Gmail]/Drafts", "[Gmail]/Spam", "[Gmail]/Important" ])

    connect_to_imap(server) { @service.sync_folders }

    assert_equal %w[INBOX Receipts Sent Drafts Junk], JSON.parse(@account.reload.synced_folders)
  end

  # iCloud has "Junk", a host with Dovecot "INBOX.spam", marked \Junk or not
  test "the server's junk folder is known as Junk, by its mark or by its name, and mail synced from it before goes along" do
    { [ "INBOX.spam", :Junk ] => "INBOX.spam", "INBOX.spam" => "INBOX.spam", "Junk" => "Junk", [ "Bulk", :Junk ] => "Bulk" }.each do |listed, name|
      connect_to_imap(FakeImapServer.new(folders: [ "INBOX", listed ])) { @service.sync_folders }

      assert_equal %w[INBOX Junk], JSON.parse(@account.reload.synced_folders), name
      assert_equal [ "Junk" ], @account.other_folders_to_sync, name
    end

    # A junk folder by a name that wasn't known before was synced as a folder of its own
    earlier = mails_messages(:inbox_read)
    earlier.update!(folder: "INBOX.Junk", uid: 5)
    connect_to_imap(FakeImapServer.new(folders: [ "INBOX", [ "INBOX.Junk", :Junk ] ])) { @service.sync_folders }

    assert_equal [ "Junk", false, 5 ], [ earlier.reload.folder, earlier.trashed?, earlier.uid ]
    assert_not_includes @account.custom_folders, "INBOX.Junk"
  end

  # On a host with a spam filter and webmail both, the filter's folder is the one mail lands in
  test "of several junk folders the one with mail in it is Junk, and the empty others aren't listed" do
    server = FakeImapServer.new(folders: [ "INBOX", "INBOX.Junk", "INBOX.spam" ], counts: { "INBOX.spam" => 3 })
    connect_to_imap(server) { @service.sync_folders }
    assert_equal %w[INBOX Junk], JSON.parse(@account.reload.synced_folders)

    connect_to_imap(server) { ImapSyncService.new(@account).sync_folder("Junk") }
    assert_equal [ "INBOX.spam" ], server.selected
  end

  # As a webhost's Dovecot has them: "Spam" and "Junk" marked, the spam filter's "INBOX.spam" not
  test "of several empty junk folders the one the server marks is Junk, and one it won't open counts for nothing" do
    folders = [ "INBOX", [ "Spam", :Junk ], "INBOX.spam", [ "Junk", :Junk ] ]
    server = FakeImapServer.new(folders: folders, counts: { "Junk" => nil })
    connect_to_imap(server) do
      @service.sync_folders
      @service.sync_folder("Junk")
    end
    assert_equal %w[INBOX Junk], JSON.parse(@account.reload.synced_folders)
    assert_empty @account.custom_folders
    assert_equal [ "Spam" ], server.selected

    # Once the spam filter puts mail in its folder, that is the junk folder
    server = FakeImapServer.new(folders: folders, counts: { "Junk" => nil, "INBOX.spam" => 2 })
    connect_to_imap(server) { ImapSyncService.new(@account).sync_folder("Junk") }
    assert_equal [ "INBOX.spam" ], server.selected
  end

  test "a second junk folder with mail in it stays one of the account's own" do
    server = FakeImapServer.new(folders: [ "INBOX", [ "Junk", :Junk ], "INBOX.spam" ], counts: { "Junk" => 5, "INBOX.spam" => 2 })

    connect_to_imap(server) { @service.sync_folders }

    assert_equal %w[INBOX Junk INBOX.spam], JSON.parse(@account.reload.synced_folders)
    assert_equal [ "INBOX.spam" ], @account.custom_folders
  end

  test "the trash and junk are synced by the server's names for them" do
    server = FakeImapServer.new(folders: [ "INBOX", [ "Deleted Messages", :Trash ], [ "INBOX.spam", :Junk ] ])

    connect_to_imap(server) do
      @service.sync_folder("Trash")
      @service.sync_folder("Junk")
    end

    assert_equal [ "Deleted Messages", "INBOX.spam" ], server.selected
  end

  test "a server that keeps its folders inside the inbox says so, and the account remembers" do
    server = FakeImapServer.new(folders: [ "INBOX", "INBOX.Receipts", [ "INBOX.Sent", :Sent ] ], capabilities: %w[IMAP4REV1 NAMESPACE], namespace: "INBOX.", delimiter: ".")

    connect_to_imap(server) { @service.sync_folders }

    assert_equal "INBOX.", @account.reload.folder_prefix
    assert_equal %w[INBOX INBOX.Receipts Sent], JSON.parse(@account.synced_folders)
    assert_equal "Receipts", @account.folder_without_prefix("INBOX.Receipts")
  end

  test "a server with its folders beside the inbox has no prefix, also when one folder is inside the inbox" do
    server = FakeImapServer.new(folders: [ "INBOX", "INBOX/Receipts", "Clients" ], capabilities: %w[IMAP4REV1 NAMESPACE])

    connect_to_imap(server) { @service.sync_folders }

    assert_equal "", @account.reload.folder_prefix
    assert_equal "INBOX/Receipts", @account.folder_without_prefix("INBOX/Receipts")
  end

  test "a server that doesn't say where its folders are has them inside the inbox when every one of them is" do
    connect_to_imap(FakeImapServer.new(folders: [ "INBOX", "INBOX.Receipts", "INBOX.Clients" ], delimiter: ".")) { @service.sync_folders }
    assert_equal "INBOX.", @account.reload.folder_prefix

    connect_to_imap(FakeImapServer.new(folders: [ "INBOX", "INBOX.Receipts", "Clients" ], delimiter: ".")) { @service.sync_folders }
    assert_equal "", @account.reload.folder_prefix

    connect_to_imap(FakeImapServer.new(folders: [ "INBOX" ], delimiter: ".")) { @service.sync_folders }
    assert_equal "", @account.reload.folder_prefix
  end

  test "a server that won't say where its folders are doesn't stop the folders from syncing" do
    @account.update!(folder_prefix: "INBOX.")
    server = FakeImapServer.new(folders: [ "INBOX", "INBOX.Receipts" ], capabilities: %w[IMAP4REV1 NAMESPACE])
    refusal = Net::IMAP::NoResponseError.new(Struct.new(:data).new(Struct.new(:text).new("Not now")))
    server.define_singleton_method(:namespace) { raise refusal }

    connect_to_imap(server) { @service.sync_folders }

    assert_equal [ "INBOX.", %w[INBOX.Receipts] ], [ @account.reload.folder_prefix, @account.custom_folders ]
  end

  test "a new folder is made where the server keeps its folders" do
    server = FakeImapServer.new(folders: [ "INBOX", "INBOX.Receipts" ], capabilities: %w[IMAP4REV1 NAMESPACE], namespace: "INBOX.", delimiter: ".")

    connect_to_imap(server) do
      assert_equal "INBOX.Clients", @service.create_folder("Clients")
      assert_equal "INBOX.Invoices", @service.create_folder("INBOX.Invoices")
    end

    assert_equal %w[INBOX.Clients INBOX.Invoices], server.created
    assert_equal %w[INBOX.Receipts INBOX.Clients INBOX.Invoices], @account.reload.custom_folders
  end

  test "a new folder keeps its name on a server with its folders beside the inbox" do
    server = FakeImapServer.new(folders: [ "INBOX" ], capabilities: %w[IMAP4REV1 NAMESPACE])

    connect_to_imap(server) { assert_equal "Clients", @service.create_folder("Clients") }

    assert_equal %w[Clients], server.created
  end

  test "an account without an archive folder archives to the server's, and mail archived before moves there" do
    archived = mails_messages(:inbox_unread)
    archived.update!(archived: true, uid: 41)
    server = FakeImapServer.new(folders: [ "INBOX", "Receipts", [ "Archives", :Archive ] ])

    assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "move_to_folder", 41, "INBOX", "Archives" ]) do
      connect_to_imap(server) { @service.sync_folders }
    end
    assert_equal "Archives", @account.reload.archive_folder

    assert_no_enqueued_jobs(only: ImapSyncJob) { connect_to_imap(server) { @service.sync_folders } }
  end

  test "an archive folder that was set stays" do
    @account.update!(archive_folder: "Done")

    connect_to_imap(FakeImapServer.new(folders: [ "INBOX", "Done", "Archive" ])) { @service.sync_folders }

    assert_equal "Done", @account.reload.archive_folder
  end

  test "mail in a trash known by its own name before is only taken for a copy when it is the same mail" do
    kept = mails_messages(:inbox_read)
    kept.update!(folder: "Trash", trashed: true, uid: 4)
    copy, other = [ kept.subject, "Something else" ].map.with_index do |subject, index|
      message = @account.messages.create!(message_id: kept.message_id, folder: "Deleted Messages", uid: 5 + index, subject: subject, from_address: kept.from_address, sent_at: kept.sent_at, to_addresses: "[]")
      @service.send(:adopt_special_folder, "Deleted Messages", "Trash")
      message
    end

    assert_not Mails::Message.exists?(copy.id)
    assert_equal [ "Trash", true, 6 ], [ other.reload.folder, other.trashed?, other.uid ]
    assert_not_equal kept.message_id, other.message_id
    assert Mails::Message.exists?(kept.id)
  end

  test "the server's trash is known as Trash, and mail synced from it before is trashed mail" do
    earlier = mails_messages(:inbox_read)
    earlier.update!(folder: "Deleted Messages", uid: 5)
    server = FakeImapServer.new(folders: [ "INBOX", [ "Deleted Messages", :Trash ] ])

    connect_to_imap(server) { @service.sync_folders }

    assert_equal %w[INBOX Trash], JSON.parse(@account.reload.synced_folders)
    assert_equal [ "Trash", true, 5 ], [ earlier.reload.folder, earlier.trashed?, earlier.uid ]
  end

  test "mail in the server's trash is trashed here, and leaves when the server empties it" do
    incoming_message.send(:save_email, fetch_data(1, mail_with_id("binned-1").to_s), "Trash")
    binned = @account.messages.find_by!(message_id: "binned-1@example.com")
    assert binned.trashed?

    @service.send(:fetch_recent_emails, FakeImap.new(uids: [], messages: []), "Trash", 50)

    assert_not Mails::Message.exists?(binned.id)
  end

  test "a discarded draft in the server's trash stays as it was written, and leaves when the server empties it" do
    draft = mails_messages(:draft_message)
    draft.move_to_trash!
    on_server = Mail.new(from: "testuser@example.com", to: "recipient@example.com", subject: "Draft email", message_id: draft.message_id, body: "With its quote")

    incoming_message.send(:save_email, fetch_data(7, on_server.to_s), "Trash")

    assert_equal [ 7, true, true, "<p>This is a draft message.</p>" ], [ draft.reload.uid, draft.draft?, draft.trashed?, draft.body_html ]
    assert_equal 1, @account.messages.where(message_id: draft.message_id).count

    reconcile("Trash", [])

    assert_not Mails::Message.exists?(draft.id)
  end

  test "a draft that was sent off and taken back stays as it was written in the trash too" do
    draft = mails_messages(:draft_message)
    draft.start_sending!
    assert draft.take_back!
    draft.move_to_trash!
    on_server = Mail.new(from: "testuser@example.com", to: "recipient@example.com", subject: "Draft email", message_id: draft.message_id, body: "With its quote")

    incoming_message.send(:save_email, fetch_data(7, on_server.to_s), "Trash")

    assert_equal [ 7, true, "<p>This is a draft message.</p>", "This is a draft message." ],
      [ draft.reload.uid, draft.draft?, draft.body_html, draft.body_plain ]
  end

  test "a draft without a UID, like one restored from the trash, replaces its copy on the server" do
    draft = mails_messages(:draft_message)
    server = FakeImapServer.new(folders: [ "INBOX", "Drafts" ], message_ids: { [ "Drafts", draft.message_id ] => [ 41 ] })

    connect_to_imap(server) { @service.save_draft(draft) }

    assert_equal [ [ 41 ] ], server.expunged
    assert_equal [ [ "Drafts", [ :Draft, :Seen ] ] ], server.appended
  end

  test "mail is deleted from the server's trash by its Message-ID" do
    server = FakeImapServer.new(folders: [ "INBOX", [ "Deleted Messages", :Trash ] ], message_ids: { [ "Deleted Messages", "<binned@example.com>" ] => [ 31 ] })

    connect_to_imap(server) { @service.delete_message_by_message_id("binned@example.com", folder: "Trash") }

    assert_equal [ "Deleted Messages" ], server.selected
    assert_equal [ [ [ 31 ], "+FLAGS", [ :Deleted ] ] ], server.stored
  end

  # --- Sent mail on the server --------------------------------------------------
  # Mail sent over SMTP only lands in the server's sent folder when the server puts it
  # there itself (Gmail, Office 365). Otherwise the sync adds it.

  test "sent mail without a copy on the server is added to its sent folder" do
    sent = @account.messages.create!(message_id: "sent-1@example.com", folder: "Sent", subject: "Plans",
      from_address: "testuser@example.com", from_name: "Test User", to_addresses: '["friend@example.com"]',
      body_plain: "Thursday?", body_html: "<p>Thursday?</p>", in_reply_to: "plans@example.com",
      references: "<plans@example.com>", read: true, sent_at: Time.utc(2026, 9, 29, 10, 32))
    server = FakeImapServer.new(folders: [ "INBOX", [ "Sent Messages", :Sent ] ])
    server.select("Sent Messages")

    connect_to_imap(server) { @service.send(:file_sent_mail, server, "Sent Messages") }

    assert_equal [ [ "Sent Messages", [ :Seen ] ] ], server.appended
    copy = Mail.new(server.appended_messages.sole[:message])
    assert_equal Time.utc(2026, 9, 29, 10, 32), server.appended_messages.sole[:date]
    assert_equal [ "sent-1@example.com", "Plans", "plans@example.com", "plans@example.com" ], [ copy.message_id, copy.subject, copy.in_reply_to, copy.references ]
    assert_equal "Test User <testuser@example.com>", copy[:from].value
    assert_equal [ "friend@example.com" ], copy.to
    assert_equal %(<p style="margin:0 0 1em 0">Thursday?</p>), copy.html_part.decoded
    assert_equal 201, sent.reload.uid
  end

  test "sent mail the server already filed itself isn't added again" do
    sent = @account.messages.create!(message_id: "sent-2@example.com", folder: "Sent", subject: "Hi",
      from_address: "testuser@example.com", to_addresses: "[]", sent_at: Time.current)
    server = FakeImapServer.new(folders: [ "INBOX", "[Gmail]/Sent Mail" ], message_ids: { [ "[Gmail]/Sent Mail", "<sent-2@example.com>" ] => [ 77 ] })
    server.select("[Gmail]/Sent Mail")

    connect_to_imap(server) { @service.send(:file_sent_mail, server, "[Gmail]/Sent Mail") }

    assert_empty server.appended
    assert_equal 77, sent.reload.uid
  end

  test "only sent mail without a UID gets a copy, drafts, trashed mail and mail that is still being sent don't" do
    @account.messages.create!(message_id: "draft-9@local", folder: "Sent", draft: true, from_address: "testuser@example.com", to_addresses: "[]")
    @account.messages.create!(message_id: "sending-9@example.com", folder: "Sent", sending: true, from_address: "testuser@example.com", to_addresses: "[]")
    @account.messages.create!(message_id: "trashed-9@example.com", folder: "Sent", trashed: true, from_address: "testuser@example.com", to_addresses: "[]")
    server = FakeImapServer.new(folders: [ "INBOX", "Sent" ])

    connect_to_imap(server) { @service.send(:file_sent_mail, server, "Sent") }

    assert_empty server.appended
    assert_empty server.searched
  end

  test "syncing the sent folder adds the copies after fetching" do
    @account.messages.create!(message_id: "sent-3@example.com", folder: "Sent", subject: "Hi",
      from_address: "testuser@example.com", to_addresses: "[]", sent_at: Time.current)
    server = FakeImapServer.new(folders: [ "INBOX", [ "Sent Messages", :Sent ] ])
    server.define_singleton_method(:uid_search) { |criteria| criteria == [ "ALL" ] ? [] : super(criteria) }

    connect_to_imap(server) { @service.sync_sent }

    assert_equal [ "Sent Messages" ], server.selected
    assert_equal [ [ "Sent Messages", [ :Seen ] ] ], server.appended
  end

  # --- Moving mail by Message-ID ----------------------------------------------
  # A moved message gets a new UID in its new folder, so the UID stored before the
  # move can belong to another message there.

  test "mail is found by its whole Message-ID and moved" do
    server = FakeImapServer.new(folders: [ "INBOX", "Archive" ], message_ids: { [ "Archive", "<msg-006@example.com>" ] => [ 12 ] })

    connect_to_imap(server) do
      @service.move_to_folder_by_message_id("msg-006@example.com", source_folder: "Archive", destination_folder: "INBOX")
    end

    assert_equal [ "Archive" ], server.selected
    assert_equal [ [ "HEADER", "Message-ID", "<msg-006@example.com>" ] ], server.searched
    assert_equal [ [ [ 12 ], "INBOX" ] ], server.copied
    assert_equal [ [ [ 12 ], "+FLAGS", [ :Deleted ] ] ], server.stored
  end

  test "mail that isn't in the folder anymore is left alone" do
    server = FakeImapServer.new(folders: [ "INBOX", "Archive" ])

    connect_to_imap(server) do
      @service.move_to_folder_by_message_id("<gone@example.com>", source_folder: "Archive", destination_folder: "INBOX")
    end

    assert_equal [ [ "HEADER", "Message-ID", "<gone@example.com>" ] ], server.searched
    assert_empty server.copied
    assert_empty server.stored
  end

  # --- Removing mail from a folder ----------------------------------------------
  # A plain EXPUNGE also removes messages that other mail clients flagged \Deleted.

  test "deleting a message removes only that message when the server supports UIDPLUS" do
    server = FakeImapServer.new(capabilities: %w[IMAP4REV1 UIDPLUS])

    connect_to_imap(server) { @service.delete_message(101, folder: "INBOX") }

    assert_equal [ [ 101, "+FLAGS", [ :Deleted ] ] ], server.stored
    assert_equal [ 101 ], server.expunged
  end

  test "deleting a message falls back to a plain expunge on servers without UIDPLUS" do
    server = FakeImapServer.new(capabilities: %w[IMAP4REV1])

    connect_to_imap(server) { @service.delete_message(101, folder: "INBOX") }

    assert_equal [ :all ], server.expunged
  end

  test "without UIDPLUS, mail another program flagged as deleted stays, with its flag" do
    server = FakeImapServer.new(capabilities: %w[IMAP4REV1], folders: [ "INBOX", "Receipts" ], message_ids: { [ "INBOX", "DELETED" ] => [ 7, 8, 101 ] },
      flags: { [ "INBOX", 7 ] => [ :Deleted ], [ "INBOX", 8 ] => [ :Seen, :Deleted ], [ "INBOX", 101 ] => [], [ "INBOX", 102 ] => [] })
    gone = []
    server.define_singleton_method(:expunge) { gone << @flags.select { |_, flags| flags.include?(:Deleted) }.keys.map(&:last) }

    connect_to_imap(server) do
      @service.delete_message(101, folder: "INBOX")
      server.instance_variable_get(:@flags).delete([ "INBOX", 101 ])
      @service.move_to_folder(102, source_folder: "INBOX", destination_folder: "Receipts")
    end

    assert_equal [ [ 101 ], [ 102 ] ], gone
    assert_equal [ [ :Deleted ], [ :Seen, :Deleted ] ], [ 7, 8 ].map { |uid| server.instance_variable_get(:@flags)[[ "INBOX", uid ]] }
  end

  test "without UIDPLUS, the others get their flag back when the server refuses to remove" do
    server = FakeImapServer.new(capabilities: %w[IMAP4REV1], message_ids: { [ "INBOX", "DELETED" ] => [ 7 ] }, flags: { [ "INBOX", 7 ] => [ :Deleted ] })
    server.define_singleton_method(:expunge) { raise Net::IMAP::NoResponseError, Net::IMAP::TaggedResponse.new("A1", "NO", Net::IMAP::ResponseText.new(nil, "No"), "") }

    connect_to_imap(server) do
      @service.delete_message(101, folder: "INBOX")
    rescue StandardError
      nil
    end

    assert_equal [ [ [ 7 ], "-FLAGS", [ :Deleted ] ], [ 101, "+FLAGS", [ :Deleted ] ], [ [ 7 ], "+FLAGS", [ :Deleted ] ] ], server.stored
  end

  test "IMAP4rev2 servers remove only the deleted message too" do
    server = FakeImapServer.new(capabilities: %w[IMAP4REV2])

    connect_to_imap(server) { @service.delete_message(101, folder: "INBOX") }

    assert_equal [ 101 ], server.expunged
  end

  test "moving mail removes only the moved messages from the folder they leave" do
    server = FakeImapServer.new(folders: [ "INBOX", "Receipts", "Archive" ], message_ids: { [ "Archive", "<msg-006@example.com>" ] => [ 12, 13 ] })

    connect_to_imap(server) do
      @service.move_to_folder(101, source_folder: "INBOX", destination_folder: "Receipts")
      @service.move_to_folder_by_message_id("msg-006@example.com", source_folder: "Archive", destination_folder: "INBOX")
    end

    assert_equal [ 101, [ 12, 13 ] ], server.expunged
  end

  test "saving a draft again removes only its old copy" do
    draft = mails_messages(:draft_message)
    draft.update_column(:uid, 55)
    server = FakeImapServer.new(folders: [ "INBOX", "Drafts" ], message_ids: { [ "Drafts", draft.message_id ] => [ 56 ] })

    connect_to_imap(server) { @service.save_draft(draft) }

    assert_equal [ 55 ], server.expunged
    assert_equal [ [ "Drafts", [ :Draft, :Seen ] ] ], server.appended
    assert_equal 56, draft.reload.uid
  end

  # --- UTF-8 safety -----------------------------------------------------------
  # IMAP servers regularly return non-UTF-8 bytes; the service must not crash.

  test "safe_utf8 returns nil for nil" do
    assert_nil incoming_message.send(:safe_utf8, nil)
  end

  test "safe_utf8 leaves valid UTF-8 unchanged" do
    assert_equal "héllo", incoming_message.send(:safe_utf8, "héllo")
  end

  test "safe_utf8 replaces invalid bytes with the replacement character, and keeps the letters around them" do
    invalid = (+"héllo").force_encoding("ASCII-8BIT") + "\xC3".b
    result = incoming_message.send(:safe_utf8, invalid)

    assert_equal Encoding::UTF_8, result.encoding
    assert_equal "héllo�", result
    assert_equal "héllo�", incoming_message.send(:safe_utf8, "héllo\xC3")
  end

  # net-imap hands a message over as bytes; its Content-Type says which letters they are

  test "a mail of one part keeps its letters, however it was encoded for the way" do
    bodies = { "8bit" => "Eén café kost €5", "quoted-printable" => [ "Eén café kost €5" ].pack("M"), "base64" => [ "Eén café kost €5" ].pack("m") }

    bodies.each do |transfer_encoding, body|
      incoming_message.send(:save_email, fetch_data(11, one_part_mail("text/plain; charset=UTF-8", body, transfer_encoding: transfer_encoding, id: transfer_encoding)), "INBOX")

      assert_equal "Eén café kost €5", @account.messages.find_by!(message_id: "#{transfer_encoding}@example.com").body_plain.strip, transfer_encoding
    end
  end

  test "a mail of only HTML keeps its letters, in the HTML and in its text" do
    incoming_message.send(:save_email, fetch_data(11, one_part_mail("text/html; charset=UTF-8", "<p>Eén café kost €5</p>")), "INBOX")

    email = @account.messages.find_by!(message_id: "one-part@example.com")
    assert_equal "<p>Eén café kost €5</p>", email.body_html
    assert_equal "Eén café kost €5", email.body_plain
  end

  test "a mail in another charset is read in that charset" do
    { "ISO-8859-1" => "Eén café", "windows-1252" => "Eén café kost €5", '"Windows-1252"' => "“Eén café”" }.each_with_index do |(charset, text), index|
      raw = one_part_mail("text/plain; charset=#{charset}", text.encode(charset.delete('"')), id: "charset-#{index}")
      incoming_message.send(:save_email, fetch_data(11, raw), "INBOX")

      assert_equal text, @account.messages.find_by!(message_id: "charset-#{index}@example.com").body_plain, charset
    end
  end

  test "a mail without a Content-Type is plain text" do
    incoming_message.send(:save_email, fetch_data(11, one_part_mail(nil, "Eén café kost €5")), "INBOX")

    email = @account.messages.find_by!(message_id: "one-part@example.com")
    assert_equal "Eén café kost €5", email.body_plain
    assert_nil email.body_html
  end

  test "text that doesn't name its charset is read as UTF-8 when it is that, and as Windows-1252 otherwise" do
    incoming_message.send(:save_email, fetch_data(11, one_part_mail("text/plain", "Eén café kost €5", id: "unnamed-utf8")), "INBOX")
    incoming_message.send(:save_email, fetch_data(12, one_part_mail("text/plain", "Eén café kost €5".encode("Windows-1252"), id: "unnamed-1252")), "INBOX")
    incoming_message.send(:save_email, fetch_data(13, one_part_mail("text/plain; charset=us-ascii", "Eén café kost €5", id: "wrongly-named")), "INBOX")
    incoming_message.send(:save_email, fetch_data(14, one_part_mail(nil, "Eén café".encode("ISO-8859-1"), id: "no-type-latin")), "INBOX")
    incoming_message.send(:save_email, fetch_data(15, one_part_mail("text/plain; charset=utf-7", "Eén café kost €5", id: "unreadable-charset")), "INBOX")

    assert_equal [ "Eén café kost €5" ] * 3 + [ "Eén café", "Eén café kost €5" ],
      %w[unnamed-utf8 unnamed-1252 wrongly-named no-type-latin unreadable-charset].map { |id| @account.messages.find_by!(message_id: "#{id}@example.com").body_plain }
  end

  test "the parts of a mail that don't name their charset keep their letters too" do
    raw = one_part_mail("multipart/alternative; boundary=b", "--b\r\nContent-Type: text/plain\r\nContent-Transfer-Encoding: 8bit\r\n\r\nEén café kost €5\r\n" \
      "--b\r\nContent-Type: text/html\r\nContent-Transfer-Encoding: 8bit\r\n\r\n<p>Eén café kost €5</p>\r\n--b--\r\n")
    incoming_message.send(:save_email, fetch_data(11, raw), "INBOX")

    email = @account.messages.find_by!(message_id: "one-part@example.com")
    assert_equal [ "Eén café kost €5", "<p>Eén café kost €5</p>" ], [ email.body_plain.strip, email.body_html.strip ]
  end

  test "a byte that is no letter in the mail's charset is replaced, the rest is kept" do
    incoming_message.send(:save_email, fetch_data(11, one_part_mail("text/plain; charset=UTF-8", "caf\xC3\xA9 \x81 thee".b)), "INBOX")

    assert_equal "café � thee", @account.messages.find_by!(message_id: "one-part@example.com").body_plain
  end

  # --- Fetching and attachments -------------------------------------------------
  # Attachments come from the downloaded message itself. Some servers send
  # BODYSTRUCTUREs that net-imap can't parse, which failed the whole sync.

  test "fetches messages without asking for BODYSTRUCTURE" do
    imap = FakeImap.new(uids: [ 7 ], messages: [ fetch_data(7, report_mail.to_s) ])

    @service.send(:fetch_recent_emails, imap, "Projects", 50)

    assert_equal [ "UID", "ENVELOPE", "FLAGS", "INTERNALDATE", "BODY.PEEK[]" ], imap.fetched_attrs
    assert @account.messages.exists?(folder: "Projects", uid: 7)
  end

  test "a message that comes back without its UID is not saved" do
    # What iCloud sent for two mails moved to the trash by another connection while a sync fetched them
    envelope = Net::IMAP::Envelope.new(nil, nil, nil, nil, nil, nil, nil, nil, nil, "<moving@example.com>")
    incoming_message.send(:save_email, Net::IMAP::FetchData.new(1, { "ENVELOPE" => envelope }), "INBOX")

    assert_not @account.messages.exists?(message_id: "moving@example.com")
  end

  test "a message that comes back with its UID but without the message is not saved" do
    # What iCloud sent for a mail in the inbox that another mail program had just moved to the trash
    envelope = Net::IMAP::Envelope.new(nil, nil, nil, nil, nil, nil, nil, nil, nil, "<moving@example.com>")
    incoming_message.send(:save_email, Net::IMAP::FetchData.new(1, { "UID" => 31, "ENVELOPE" => envelope, "FLAGS" => [] }), "INBOX")

    assert_not @account.messages.exists?(message_id: "moving@example.com")
  end

  test "a message that comes back as nothing at all is not saved" do
    # What came for two mails from Amazon SES (2026-11-16): a Message-ID, a UID, and an empty message
    envelope = Net::IMAP::Envelope.new(nil, nil, nil, nil, nil, nil, nil, nil, nil, "<ses@us-west-2.amazonses.com>")
    incoming_message.send(:save_email, Net::IMAP::FetchData.new(1, { "UID" => 33, "ENVELOPE" => envelope, "FLAGS" => [], "BODY[]" => "" }), "INBOX")

    assert_not @account.messages.exists?(message_id: "ses@us-west-2.amazonses.com")
  end

  test "an empty row saved before is let go of, and the mail fetched again as the server has it" do
    empty = @account.messages.create!(message_id: "ses@us-west-2.amazonses.com", folder: "INBOX", uid: 33, read: false)
    raw = Mail.new(from: "noreply@example.com", to: "me@example.com", subject: "Your receipt", body: "Thanks", message_id: "<ses@us-west-2.amazonses.com>").to_s
    imap = Object.new
    imap.define_singleton_method(:uid_search) { |*| [ 33 ] }
    fetched = fetch_data(33, raw)
    imap.define_singleton_method(:uid_fetch) { |uids, *| uids.include?(33) ? [ fetched ] : [] }

    @service.send(:fetch_recent_emails, imap, "INBOX", 50)

    assert_not Mails::Message.exists?(empty.id)
    message = @account.messages.find_by!(message_id: "ses@us-west-2.amazonses.com", folder: "INBOX")
    assert_equal [ "Your receipt", "ann@example.com", 33 ], [ message.subject, message.from_address, message.uid ]
  end

  test "an empty row whose mail still comes back empty is gone, and stays gone" do
    @account.messages.create!(message_id: "ses@us-west-2.amazonses.com", folder: "INBOX", uid: 33, read: false)
    envelope = Net::IMAP::Envelope.new(nil, nil, nil, nil, nil, nil, nil, nil, nil, "<ses@us-west-2.amazonses.com>")
    imap = Object.new
    imap.define_singleton_method(:uid_search) { |*| [ 33 ] }
    imap.define_singleton_method(:uid_fetch) { |*| [ Net::IMAP::FetchData.new(1, { "UID" => 33, "ENVELOPE" => envelope, "FLAGS" => [], "BODY[]" => "" }) ] }

    @service.send(:fetch_recent_emails, imap, "INBOX", 50)

    assert_not @account.messages.exists?(message_id: "ses@us-west-2.amazonses.com")
  end

  test "a message that comes back as only its Message-ID is not saved, and doesn't empty one saved before" do
    # What iCloud sent for two GitHub mails trashed here while a sync fetched the inbox (2026-11-17)
    envelope = Net::IMAP::Envelope.new(nil, nil, nil, nil, nil, nil, nil, nil, nil, "<pull/1001/c69@github.com>")
    stub = ->(uid) { Net::IMAP::FetchData.new(1, { "UID" => uid, "ENVELOPE" => envelope, "FLAGS" => [], "BODY[]" => "Message-ID: <pull/1001/c69@github.com>\r\n\r\n" }) }
    incoming_message.send(:save_email, stub.(40), "INBOX")
    assert_not @account.messages.exists?(message_id: "pull/1001/c69@github.com")

    raw = Mail.new(from: "ann@example.com", to: "me@example.com", subject: "Review", body: "Looks good", message_id: "<pull/1001/c69@github.com>").to_s
    incoming_message.send(:save_email, fetch_data(41, raw), "INBOX")
    incoming_message.send(:save_email, stub.(41), "INBOX")
    assert_equal "Review", @account.messages.find_by!(message_id: "pull/1001/c69@github.com").subject
  end

  test "an empty row without a UID is let go of too, and mail without one that has something in it stays" do
    empty = @account.messages.create!(message_id: "pull/1001@github.com", folder: "INBOX", uid: nil, read: false, body_plain: "")
    moving = @account.messages.create!(message_id: "moving@example.com", folder: "INBOX", uid: nil, subject: "Just restored", from_address: "ann@example.com")
    imap = Object.new
    imap.define_singleton_method(:uid_search) { |*| [] }

    @service.send(:fetch_recent_emails, imap, "INBOX", 50)

    assert_not Mails::Message.exists?(empty.id)
    assert Mails::Message.exists?(moving.id)
  end

  test "a mail already saved is not emptied by a fetch that comes back without the message" do
    raw = Mail.new(from: "ann@example.com", to: "me@example.com", subject: "Report", body: "The numbers", message_id: "<report@example.com>").to_s
    incoming_message.send(:save_email, fetch_data(32, raw), "INBOX")
    envelope = Net::IMAP::Envelope.new(nil, nil, nil, nil, nil, nil, nil, nil, nil, "<report@example.com>")
    incoming_message.send(:save_email, Net::IMAP::FetchData.new(1, { "UID" => 32, "ENVELOPE" => envelope, "FLAGS" => [] }), "INBOX")

    message = @account.messages.find_by!(message_id: "report@example.com", folder: "INBOX")
    assert_equal "Report", message.subject
    assert_includes message.body_plain, "The numbers"
  end

  test "a sender's name loses the quotes and escapes of the header" do
    incoming_message.send(:save_email, fetch_data(9, report_mail.to_s, from_name: '"Ann Example \\\\(Acme\\\\)"'), "INBOX")

    assert_equal "Ann Example (Acme)", @account.messages.find_by!(message_id: "report-9@example.com").from_name
  end

  test "a sender's name keeps quotes around a part of it" do
    incoming_message.send(:save_email, fetch_data(9, report_mail.to_s, from_name: 'Ann "The Boss" Example'), "INBOX")

    assert_equal 'Ann "The Boss" Example', @account.messages.find_by!(message_id: "report-9@example.com").from_name
  end

  test "saves attachments from the downloaded message, with decoded names" do
    incoming_message.send(:save_email, fetch_data(9, report_mail.to_s), "INBOX")

    email = @account.messages.find_by!(message_id: "report-9@example.com")
    assert email.has_attachments
    attachment = email.attachments.sole
    assert_equal [ "café.pdf", "application/pdf", 16 ], [ attachment.filename, attachment.content_type, attachment.file_size ]
    assert_equal "%PDF-1.4 numbers", attachment.file.download
    assert_equal "See the numbers attached.", email.body_plain.strip
  end

  test "inline parts only count as attachments when they have a file name" do
    mail = Mail.new(from: "ann@example.com", to: "me@example.com", subject: "Pictures", message_id: "<pictures-3@example.com>")
    mail.html_part = Mail::Part.new(content_type: "text/html; charset=UTF-8", body: "<p>Look</p>")
    mail.add_part Mail::Part.new(content_type: "image/png", content_disposition: "inline", content_id: "<logo>", body: "PNG-unnamed")
    mail.add_part Mail::Part.new(content_type: "image/png", content_disposition: "inline; filename=photo.png", body: "PNG-named")

    incoming_message.send(:save_email, fetch_data(3, mail.to_s), "INBOX")

    email = @account.messages.find_by!(message_id: "pictures-3@example.com")
    assert_equal [ "photo.png" ], email.attachments.map(&:filename)
  end

  # A group ("undisclosed-recipients:;", "team: ann@example.com, bob@example.com;") is listed
  # in the envelope as a start and an end without a host, around its members

  test "the names of groups among the recipients aren't addresses" do
    incoming_message.send(:save_email, fetch_data(8, mail_with_id("groups-8").to_s,
      to: [ [ "undisclosed-recipients", nil ], [ nil, nil ] ],
      cc: [ [ "team", nil ], %w[ann example.com], %w[bob example.com], [ nil, nil ], %w[cc example.com] ]), "INBOX")

    email = @account.messages.find_by!(message_id: "groups-8@example.com")
    assert_equal [], email.to_addresses_list
    assert_equal %w[ann@example.com bob@example.com cc@example.com], email.cc_addresses_list
    assert_nil email.recipient_names
  end

  test "names from To and Cc of incoming mail are kept for names_for and names_in while addresses stay bare" do
    incoming_message.send(:save_email, fetch_data(19, mail_with_id("named-cc").to_s,
      to: [ [ "me", "example.com", "Me Myself" ], [ "Ann", "Example.com", '"Ann Example \\(Acme\\)"' ], [ "same", "example.com", "same@example.com" ] ],
      cc: [ [ "team", nil ], [ "ann", "example.com", "Ann Old" ], [ "zoe", "example.com", "=?UTF-8?B?Wm/DqyBFeA==?=" ], [ "plain", "example.com", nil ], [ nil, nil ] ]), "INBOX")

    email = @account.messages.find_by!(message_id: "named-cc@example.com")
    assert_equal %w[me@example.com Ann@Example.com same@example.com], email.to_addresses_list
    assert_equal %w[ann@example.com zoe@example.com plain@example.com], email.cc_addresses_list
    assert_equal({ "me@example.com" => "Me Myself", "ann@example.com" => "Ann Example (Acme)", "zoe@example.com" => "Zoë Ex" }, email.recipient_names)
    assert_equal({ "zoe@example.com" => "Zoë Ex", "me@example.com" => "Me Myself" }, @account.names_for([ "Zoe@example.com", "me@example.com", "same@example.com", "plain@example.com" ]))
    assert_equal "Zoë Ex", @account.names_in([ email ])["zoe@example.com"]
  end

  test "a named recipient in Cc is kept when the same address appears unnamed in To" do
    incoming_message.send(:save_email, fetch_data(20, mail_with_id("cc-only-name").to_s,
      to: [ [ "ann", "example.com", nil ] ],
      cc: [ [ "ann", "example.com", "Ann Lee" ] ]), "INBOX")

    email = @account.messages.find_by!(message_id: "cc-only-name@example.com")
    assert_equal({ "ann@example.com" => "Ann Lee" }, email.recipient_names)
  end

  test "a mail with only HTML gets the HTML's text as its text" do
    mail = Mail.new(from: "ann@example.com", to: "me@example.com", subject: "Code", message_id: "<html-only@example.com>",
      content_type: "text/html; charset=UTF-8", body: "<!DOCTYPE html><html><head><title>Code</title></head><body><p>Your code is 1234</p></body></html>")

    incoming_message.send(:save_email, fetch_data(5, mail.to_s), "INBOX")

    email = @account.messages.find_by!(message_id: "html-only@example.com")
    assert_equal "Your code is 1234", email.body_plain
    assert_includes email.body_html, "<p>Your code is 1234</p>"
  end

  test "a reply to several messages is saved, as a reply to the first" do
    mail = mail_with_id("reply-4")
    mail.header["In-Reply-To"] = "<first@example.com> <second@example.com>"

    incoming_message.send(:save_email, fetch_data(4, mail.to_s), "INBOX")

    assert_equal "first@example.com", @account.messages.find_by!(message_id: "reply-4@example.com").in_reply_to
  end

  test "a picture in the text keeps its Content-ID" do
    mail = Mail.new(from: "ann@example.com", to: "me@example.com", subject: "Logo", message_id: "<logo-6@example.com>")
    mail.html_part = Mail::Part.new(content_type: "text/html; charset=UTF-8", body: %(<img src="cid:image001.png@01DD">))
    mail.add_part Mail::Part.new(content_type: "image/png", content_disposition: "inline; filename=image001.png", content_id: "<image001.png@01DD>", body: "PNG")

    incoming_message.send(:save_email, fetch_data(6, mail.to_s), "INBOX")

    assert_equal "image001.png@01DD", @account.messages.find_by!(message_id: "logo-6@example.com").attachments.sole.content_id
  end

  test "attachments saved without their Content-IDs get them from the server" do
    email = @account.messages.create!(message_id: "screenshot@example.com", folder: "Clients", uid: 12, subject: "Look",
      from_address: "ann@example.com", body_html: %(<img src="cid:AF1A5176-1D79">), sent_at: Time.current)
    screenshot = email.attachments.create!(filename: "Screenshot.png", content_type: "image/png", file_size: 3)
    report = email.attachments.create!(filename: "report.pdf", content_type: "application/pdf", file_size: 3)

    mail = Mail.new(from: "ann@example.com", to: "me@example.com", subject: "Look", message_id: "<screenshot@example.com>")
    mail.html_part = Mail::Part.new(content_type: "text/html; charset=UTF-8", body: %(<img src="cid:AF1A5176-1D79">))
    mail.add_part Mail::Part.new(content_type: "image/png", content_disposition: "inline; filename=Screenshot.png", content_id: "<AF1A5176-1D79>", body: "PNG")
    mail.add_part Mail::Part.new(content_type: "application/pdf", content_disposition: "attachment; filename=report.pdf", body: "PDF")
    server = FakeImapServer.new(folders: [ "INBOX", "Clients" ], messages: { [ "Clients", 12 ] => mail.to_s })

    connect_to_imap(server) { @service.fill_in_content_ids }

    assert_equal [ "Clients" ], server.selected
    assert_equal "AF1A5176-1D79", screenshot.reload.content_id
    assert_nil report.reload.content_id
  end

  test "an invitation sent inline, the way Outlook does, is found" do
    mail = Mail.new(from: "olivia@example.com", to: "me@example.com", subject: "Invitation: Budget review", message_id: "<outlook-invite@example.com>")
    mail.text_part = Mail::Part.new(content_type: "text/plain; charset=UTF-8", body: "You're invited")
    mail.add_part Mail::Part.new(content_type: "text/calendar; charset=UTF-8; method=REQUEST", body: <<~ICS)
      BEGIN:VCALENDAR
      VERSION:2.0
      METHOD:REQUEST
      BEGIN:VEVENT
      UID:outlook-1@example.com
      DTSTART:20261002T130000Z
      DTEND:20261002T140000Z
      SUMMARY:Budget review
      END:VEVENT
      END:VCALENDAR
    ICS

    incoming_message.send(:save_email, fetch_data(4, mail.to_s), "INBOX")

    email = @account.messages.find_by!(message_id: "outlook-invite@example.com")
    assert_empty email.attachments
    assert_equal [ "outlook-1@example.com" ], email.calendar_invites.map(&:uid)
  end

  test "an attachment over the size limit is skipped, the email is still saved" do
    stub_const(Mails::IncomingMessage, :MAX_ATTACHMENT_SIZE, 10) do
      incoming_message.send(:save_email, fetch_data(9, report_mail.to_s), "INBOX")
    end

    email = @account.messages.find_by!(message_id: "report-9@example.com")
    assert email.has_attachments
    assert_empty email.attachments
  end

  test "a message with an empty Message-ID is saved under its UID" do
    imap = FakeImap.new(uids: [ 4, 5, 6 ], messages: [
      fetch_data(4, mail_with_id("empty-4").to_s, message_id: "<>"), fetch_data(5, mail_with_id("empty-5").to_s, message_id: ""),
      fetch_data(6, mail_with_id("empty-6").to_s, message_id: " ")
    ])

    @service.send(:fetch_recent_emails, imap, "INBOX", 50)

    assert_equal [ [ 4, "4@imap.example.com", "empty-4" ], [ 5, "5@imap.example.com", "empty-5" ], [ 6, "6@imap.example.com", "empty-6" ] ],
      @account.messages.where(folder: "INBOX", uid: [ 4, 5, 6 ]).order(:uid).pluck(:uid, :message_id, :subject)
  end

  test "a message that can't be saved is reported, and the rest of its folder is synced" do
    imap = FakeImap.new(uids: [ 4, 5, 6 ], messages: [ 4, 5, 6 ].map { |uid| fetch_data(uid, mail_with_id("m-#{uid}").to_s) })
    @service.send(:incoming_message).define_singleton_method(:save) do |msg, folder|
      raise ActiveRecord::RecordInvalid, Mails::Message.new if msg.attr["UID"] == 5
      super(msg, folder)
    end

    report = assert_error_reported(ActiveRecord::RecordInvalid) do
      assert_nothing_raised { @service.send(:fetch_recent_emails, imap, "Projects", 50) }
    end

    assert_equal [ 4, 6 ], @account.messages.where(folder: "Projects").order(:uid).pluck(:uid)
    assert_equal({ mail_account_id: @account.id, folder: "Projects", uid: 5 }, report.context.slice(:mail_account_id, :folder, :uid))
  end

  test "a server on a local address isn't contacted" do
    @account.update!(imap_host: "127.0.0.1", password: "typed-again")

    error = assert_raises(ImapSyncService::ConnectionError) { @service.sync_folders }
    assert_match "local address", error.message
  end

  test "a folder net-imap can't parse doesn't stop the sync" do
    @service.define_singleton_method(:connect) do
      raise Net::IMAP::ResponseParseError, "unexpected NIL (expected QUOTED or LITERAL)"
    end

    assert_nothing_raised { @service.sync_folder("Projects") }
  end

  # --- A folder numbered anew (UIDVALIDITY) ---------------------------------------

  test "the numbering of a folder is remembered, and nothing else happens the first time" do
    before = @account.messages.order(:id).pluck(:id, :uid)
    connect_to_imap(renumbered_server("Projects" => {})) { @service.sync_folder("Projects") }

    assert_equal({ "Projects" => 2 }, @account.reload.uid_validities)
    assert_equal before, @account.messages.order(:id).pluck(:id, :uid)
  end

  test "mail of a folder numbered anew gets its new numbers and stays what it was" do
    one, two, gone = %w[one two gone].each_with_index.map { |id, index| save_in_projects(index + 1, id) }
    one.update_columns(subject: "Kept as it was")
    @account.remember_uid_validity("Projects", 1)
    # The old numbers are other mail's now
    server = renumbered_server("Projects" => { 1 => "two", 2 => "one", 3 => "new" })

    last_event = Event.maximum(:id).to_i
    connect_to_imap(server) do
      @service.sync_folder("Projects", limit: 0)
      @service.record_events(complete: true)
    end

    assert_equal [ 2, "Kept as it was" ], [ one.reload.uid, one.subject ]
    assert_equal 1, two.reload.uid
    assert_not Mails::Message.exists?(gone.id)
    assert_equal 3, @account.messages.find_by!(message_id: "new@example.com").uid
    assert_equal 2, @account.reload.uid_validities["Projects"]
    # Only the mail that came in meanwhile is news
    new = @account.messages.find_by!(message_id: "new@example.com")
    assert_equal [ [ "mail.received", new.id ] ], Event.where(id: last_event + 1..).pluck(:kind, :record_id)
  end

  test "archived mail and drafts the renumbered folder doesn't have stay, without a number" do
    archived, draft = save_in_projects(1, "archived"), save_in_projects(2, "draft")
    archived.update_columns(archived: true)
    draft.update_columns(draft: true, message_id: "<draft@example.com>")
    @account.remember_uid_validity("Projects", 1)

    connect_to_imap(renumbered_server("Projects" => { 9 => "draft" })) { @service.sync_folder("Projects", limit: 0) }

    assert_equal [ nil, 9 ], [ archived.reload.uid, draft.reload.uid ]
  end

  test "mail named after its number isn't taken for the mail that has the number now" do
    kept = save_in_projects(1, "nameless")
    kept.update_columns(archived: true, message_id: "1@imap.example.com")
    fetched = save_in_projects(2, "nameless-2")
    fetched.update_columns(message_id: "2@imap.example.com")
    @account.remember_uid_validity("Projects", 1)

    save_in_projects(3, "other")
    connect_to_imap(renumbered_server("Projects" => { 7 => "other" })) { @service.sync_folder("Projects") }

    assert_nil kept.reload.uid
    assert_not_equal "1@imap.example.com", kept.message_id
    assert_not Mails::Message.exists?(fetched.id)
  end

  test "mail the server doesn't tell of is searched for before it counts as gone" do
    untold, gone, told = save_in_projects(1, "untold"), save_in_projects(2, "gone"), save_in_projects(3, "told")
    archived = save_in_projects(4, "archived").tap { |message| message.update_columns(archived: true) }
    @account.remember_uid_validity("Projects", 1)
    server = renumbered_server("Projects" => { 5 => "untold", 6 => "told", 8 => "archived" },
      message_ids: { [ "Projects", "<untold@example.com>" ] => [ 5 ], [ "Projects", "<archived@example.com>" ] => [ 8 ] })
    server.define_singleton_method(:uid_fetch) { |uids, attrs| super(uids - [ 5, 8 ], attrs) }

    connect_to_imap(server) { @service.sync_folder("Projects") }

    assert_equal [ 5, 6, 8 ], [ untold, told, archived ].map { |message| message.reload.uid }
    assert_predicate archived, :archived?
    assert_not Mails::Message.exists?(gone.id)
    assert_equal 2, @account.reload.uid_validities["Projects"]
  end

  test "a server that refuses to tell which mail it has is asked for each" do
    message = save_in_projects(1, "one")
    @account.remember_uid_validity("Projects", 1)
    server = renumbered_server("Projects" => { 5 => "one" }, message_ids: { [ "Projects", "<one@example.com>" ] => [ 5 ] })
    server.define_singleton_method(:uid_fetch) do |uids, attrs|
      next super(uids, attrs) if attrs.include?("BODY.PEEK[]")
      raise Net::IMAP::NoResponseError, Net::IMAP::TaggedResponse.new("A1", "NO", Net::IMAP::ResponseText.new(nil, "Broken message"), "")
    end

    connect_to_imap(server) { @service.sync_folder("Projects") }
    assert_equal 5, message.reload.uid
  end

  test "sent mail isn't filed on the server again when it doesn't tell of all it has" do
    @account.messages.where(folder: "Sent").destroy_all
    save_in_projects(1, "deleted-elsewhere").update_columns(folder: "Sent")
    save_in_projects(2, "nameless").update_columns(folder: "Sent", message_id: "2@imap.example.com")
    @account.remember_uid_validity("Sent", 1)
    server = FakeImapServer.new(folders: [ "INBOX", [ "Sent", :Sent ] ], uid_validities: { "Sent" => 2 },
      messages: { [ "Sent", 7 ] => mail_with_id("untold").to_s })
    server.define_singleton_method(:uid_fetch) { |_uids, _attrs| [] }

    connect_to_imap(server) { @service.sync_sent }

    assert_empty server.appended
    assert_equal [ nil ], @account.messages.where(folder: "Sent").pluck(:uid).uniq
  end

  test "a draft thrown away after the drafts folder was numbered anew is found by its Message-ID" do
    @account.remember_uid_validity("Drafts", 1)
    server = FakeImapServer.new(folders: [ "INBOX", [ "Drafts", :Drafts ] ], uid_validities: { "Drafts" => 2 },
      message_ids: { [ "Drafts", "<draft-1@local>" ] => [ 9 ] })

    connect_to_imap(server) do
      @service.delete_draft(7, message_id: "<draft-1@local>")
      @service.delete_draft(7)
    end
    assert_equal [ [ 9 ] ], server.expunged
  end

  test "a folder that is empty right after it was numbered anew keeps its mail until it is full again" do
    messages = %w[one two].each_with_index.map { |id, index| save_in_projects(index + 1, id) }
    note = @account.notes.create!(user: users(:one), thread_key: messages.first.thread_key, body: "Call back")
    label = @account.labels.create!(thread_key: messages.first.thread_key, name: "Work")
    @account.remember_uid_validity("Projects", 1)

    connect_to_imap(renumbered_server("Projects" => {})) { @service.sync_folder("Projects") }
    assert_equal [ nil, nil ], messages.map { |message| message.reload.uid }
    assert messages.all?(&:missing_since)

    # Missing for almost a day, and then there again, with the dates it had
    server = renumbered_server("Projects" => { 1 => "two", 2 => "one" })
    travel 23.hours
    connect_to_imap(server) { @service.sync_folder("Projects") }
    travel 2.hours
    connect_to_imap(server) { @service.sync_folder("Projects") }

    assert_equal [ [ 2, nil ], [ 1, nil ] ], messages.map { |message| message.reload.values_at(:uid, :missing_since) }
    assert_equal [ note, label ], [ @account.notes.find_by(thread_key: messages.first.thread_key), @account.labels.active.find_by(thread_key: messages.first.thread_key) ]
  end

  test "much mail gone from a folder numbered anew goes after a day, unless it is found then" do
    stub_const(ImapSyncService, :FEW_GONE, 1) do
      stays, gone, back = save_in_projects(1, "stays"), save_in_projects(2, "gone"), save_in_projects(3, "back")
      @account.remember_uid_validity("Projects", 1)
      server = renumbered_server("Projects" => { 9 => "stays" })
      connect_to_imap(server) { @service.sync_folder("Projects") }
      assert_equal [ 9, nil, nil ], [ stays, gone, back ].map { |message| message.reload.uid }

      travel 25.hours
      # In a very big folder, mail of long ago is never fetched
      server = renumbered_server("Projects" => { 9 => "stays" }, message_ids: { [ "Projects", "<back@example.com>" ] => [ 4 ] })
      connect_to_imap(server) { @service.send(:connect) { |imap| imap.select("Projects"); @service.send(:settle_missing, imap, "Projects") } }

      assert_not Mails::Message.exists?(gone.id)
      assert_equal [ 4, nil ], back.reload.values_at(:uid, :missing_since)
    end
  end

  test "sent mail that is missing isn't filed on the server again" do
    @account.messages.where(folder: "Sent").destroy_all
    save_in_projects(1, "sent").update_columns(folder: "Sent")
    @account.remember_uid_validity("Sent", 1)
    server = FakeImapServer.new(folders: [ "INBOX", [ "Sent", :Sent ] ], uid_validities: { "Sent" => 2 })

    connect_to_imap(server) { 2.times { @service.sync_sent } }

    assert_empty server.appended
    assert @account.messages.find_by!(message_id: "sent@example.com").missing_since
  end

  test "a missing draft that is restored and sent is mail in Sent like any other" do
    draft = @account.new_draft(subject: "Restored", folder: "Trash", trashed: true).tap(&:save!)
    draft.update_columns(missing_since: 2.days.ago)
    @account.restore([ draft ])
    assert_nil draft.reload.missing_since

    draft.update_columns(missing_since: 2.days.ago)
    draft.start_sending!
    assert_nil draft.reload.missing_since
  end

  test "a search the server refuses costs no mail and doesn't keep new mail out" do
    odd = save_in_projects(1, "odd")
    @account.remember_uid_validity("Projects", 1)
    server = renumbered_server("Projects" => { 7 => "new" })
    server.define_singleton_method(:uid_fetch) { |uids, attrs| attrs.include?("BODY.PEEK[]") ? super(uids, attrs) : [] }
    server.define_singleton_method(:uid_search) do |criteria|
      next super(criteria) unless criteria.first == "HEADER"
      raise Net::IMAP::NoResponseError, Net::IMAP::TaggedResponse.new("A1", "NO", Net::IMAP::ResponseText.new(nil, "Can't search"), "")
    end

    connect_to_imap(server) { @service.sync_folder("Projects") }
    travel 25.hours
    connect_to_imap(server) { ImapSyncService.new(@account.reload).sync_folder("Projects") }

    assert odd.reload.missing_since
    assert @account.messages.exists?(message_id: "new@example.com", uid: 7)
  end

  test "sent mail isn't filed while the server doesn't list what it has" do
    @account.messages.where(folder: "Sent").destroy_all
    save_in_projects(1, "sent").update_columns(folder: "Sent", uid: nil)
    server = FakeImapServer.new(folders: [ "INBOX", [ "Sent", :Sent ] ], messages: { [ "Sent", 1 ] => mail_with_id("sent").to_s })
    server.define_singleton_method(:uid_search) { |_criteria| [] }

    connect_to_imap(server) { @service.sync_sent }
    assert_empty server.appended
  end

  test "mail named after its number is fetched again and never missing" do
    save_in_projects(1, "nameless").update_columns(message_id: "1@imap.example.com")
    @account.remember_uid_validity("Projects", 1)

    connect_to_imap(renumbered_server("Projects" => { 7 => "nameless" })) { @service.sync_folder("Projects") }
    assert_equal [ [ 7, nil ] ], @account.messages.where(folder: "Projects").pluck(:uid, :missing_since)
  end

  test "a folder with mail the server doesn't list loses nothing" do
    message = save_in_projects(1, "one")
    server = FakeImapServer.new(messages: { [ "Projects", 1 ] => mail_with_id("one").to_s })
    server.define_singleton_method(:uid_search) { |_criteria| [] }

    connect_to_imap(server) { @service.sync_folder("Projects") }
    assert_equal 1, message.reload.uid
  end

  test "numbering that stopped halfway is done again" do
    message = save_in_projects(1, "one")
    @account.remember_uid_validity("Projects", 1)
    @service.define_singleton_method(:number_anew) { |*, **| raise "stopped" }
    server = renumbered_server("Projects" => { 5 => "one" })
    connect_to_imap(server) { assert_raises(RuntimeError) { @service.sync_folder("Projects") } }
    assert_equal 1, message.reload.uid

    again = ImapSyncService.new(Mails::Account.find(@account.id))
    connect_to_imap(server) { again.mark_as_read(1, folder: "Projects") }
    assert_empty server.stored
    connect_to_imap(server) { again.sync_folder("Projects") }
    assert_equal 5, message.reload.uid
  end

  test "a draft saved after the drafts folder was numbered anew replaces its own copy, not another draft" do
    draft = @account.new_draft(subject: "Mine", uid: 7).tap(&:save!)
    other = @account.new_draft(subject: "Another", uid: 8).tap(&:save!)
    @account.remember_uid_validity("Drafts", 1)
    server = FakeImapServer.new(folders: [ "INBOX", [ "Drafts", :Drafts ] ], uid_validities: { "Drafts" => 2 },
      messages: { [ "Drafts", 7 ] => "x", [ "Drafts", 9 ] => "x" },
      message_ids: { 7 => other, 9 => draft }.to_h { |uid, message| [ [ "Drafts", message.message_id ], [ uid ] ] })

    connect_to_imap(server) { @service.save_draft(draft) }

    assert_equal [ [ 9 ] ], server.expunged.map { |uids| Array(uids) }
    assert_equal 7, other.reload.uid
    assert_equal 2, @account.reload.uid_validities["Drafts"]
  end

  test "the drafts folder's numbering is remembered by saving a draft" do
    draft = @account.new_draft(subject: "Mine").tap(&:save!)
    server = FakeImapServer.new(folders: [ "INBOX", [ "Drafts", :Drafts ] ], uid_validities: { "Drafts" => 4 })
    connect_to_imap(server) { @service.save_draft(draft) }

    assert_equal 4, @account.reload.uid_validities["Drafts"]
  end

  test "mail of two folders of the server that end up in one is numbered anew" do
    @account.messages.where(folder: "Junk").destroy_all
    was_junk, joins = save_in_projects(7, "was-junk"), save_in_projects(8, "joins")
    was_junk.update_columns(folder: "Junk")
    joins.update_columns(folder: "INBOX.spam", uid: 7)
    @account.remember_uid_validity("Junk", 100)
    @account.remember_uid_validity("INBOX.spam", 200)

    @service.send(:adopt_special_folder, "INBOX.spam", "Junk")
    server = FakeImapServer.new(folders: [ "INBOX", [ "INBOX.spam", :Junk ] ], uid_validities: { "INBOX.spam" => 200 },
      messages: { [ "INBOX.spam", 7 ] => mail_with_id("joins").to_s })
    connect_to_imap(server) { @service.sync_folder("Junk") }

    assert_equal 7, joins.reload.uid
    assert_not Mails::Message.exists?(was_junk.id)
    assert_equal({ "Junk" => 200 }, @account.reload.uid_validities)
  end

  test "archived mail a renumbered folder still has is moved to the archive by its new number" do
    @account.update!(archive_folder: "Archive")
    save_in_projects(1, "waiting").update_columns(archived: true)
    @account.remember_uid_validity("Projects", 1)

    assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "move_to_folder", [ 4 ], "Projects", "Archive" ]) do
      connect_to_imap(renumbered_server("Projects" => { 4 => "waiting" })) { @service.sync_folder("Projects") }
    end
    assert_predicate @account.messages.find_by!(message_id: "waiting@example.com"), :archived?
  end

  test "archived mail without a number that another program put back is back here, unless it was archived just now" do
    @account.update!(archive_folder: "Archive")
    back, just_now = save_in_projects(1, "back"), save_in_projects(2, "just-now")
    back.update_columns(archived: true, uid: nil, updated_at: 1.day.ago)
    just_now.update_columns(archived: true, uid: nil, updated_at: Time.current)

    connect_to_imap(renumbered_server("Projects" => { 5 => "back", 6 => "just-now" })) { @service.sync_folder("Projects") }

    assert_not_predicate back.reload, :archived?
    assert_predicate just_now.reload, :archived?
  end

  test "notes on mail named after its number don't turn up at the mail that has the number now" do
    nameless = save_in_projects(1, "nameless")
    nameless.update!(message_id: "1@imap.example.com", thread_id: nil)
    note = @account.notes.create!(user: users(:one), thread_key: nameless.thread_key, body: "About the first one")
    @account.remember_uid_validity("Projects", 1)

    connect_to_imap(renumbered_server("Projects" => { 7 => "other" })) { @service.sync_folder("Projects") }
    assert_not_equal "1@imap.example.com", note.reload.thread_key
  end

  test "a server that doesn't say how a folder is numbered changes nothing" do
    message = save_in_projects(1, "one")
    @account.remember_uid_validity("Projects", 1)
    server = FakeImapServer.new(messages: { [ "Projects", 1 ] => mail_with_id("one").to_s })

    connect_to_imap(server) do
      @service.sync_folder("Projects")
      @service.mark_as_read(1, folder: "Projects")
    end

    assert_equal 1, message.reload.uid
    assert_equal 1, @account.reload.uid_validities["Projects"]
    assert_equal 1, server.stored.size
  end

  test "a change by a number from before isn't made to the mail that has it now" do
    @account.remember_uid_validity("Projects", 1)
    server = renumbered_server("Projects" => { 1 => "other" })

    connect_to_imap(server) do
      @service.mark_as_read(1, folder: "Projects")
      @service.mark_as_unread(1, folder: "Projects")
      @service.set_starred(1, true, folder: "Projects")
      @service.update_keywords(1, add: [ "work" ], folder: "Projects")
      @service.update_thread_keywords({ "Projects" => { "uids" => [ 1 ] } }, add: [ "work" ])
      @service.move_to_folder(1, source_folder: "Projects", destination_folder: "INBOX")
      @service.delete_message(1, folder: "Projects")
    end

    assert_empty server.stored + server.copied + server.expunged
  end

  test "one folder's numbering is written beside what another sync wrote meanwhile" do
    stale = Mails::Account.find(@account.id)
    stale.uid_validities
    @account.remember_uid_validity("INBOX.a \"b\"", 1)
    stale.remember_uid_validity("Sent", 2)
    assert_equal({ "INBOX.a \"b\"" => 1, "Sent" => 2 }, @account.reload.uid_validities)

    @account.folder_renamed("INBOX.a \"b\"", "INBOX.c")
    assert_equal({ "INBOX.c" => 1, "Sent" => 2 }, @account.reload.uid_validities)
  end

  # --- Folders -----------------------------------------------------------------
  # A message can be in several folders on the server (Mail.app lists it in each),
  # and folders other than INBOX and Sent hold mail of any age.

  test "a message in two folders is kept in both" do
    incoming_message.send(:save_email, fetch_data(5, report_mail.to_s), "INBOX")
    incoming_message.send(:save_email, fetch_data(9, report_mail.to_s), "Archive")
    incoming_message.send(:save_email, fetch_data(5, report_mail.to_s), "INBOX")

    copies = @account.messages.where(message_id: "report-9@example.com").order(:folder)
    assert_equal [ [ "Archive", 9 ], [ "INBOX", 5 ] ], copies.pluck(:folder, :uid)
    assert_equal 1, copies.distinct.count(:thread_id)
  end

  test "old mail in other folders is synced too" do
    imap = FakeImap.new(uids: [ 1, 2 ], recent_uids: [ 2 ], messages: [ fetch_data(1, mail_with_id("old-1").to_s), fetch_data(2, mail_with_id("new-2").to_s) ])

    @service.send(:fetch_recent_emails, imap, "Projects", 50)

    assert_equal [ 1, 2 ], @account.messages.where(folder: "Projects").order(:uid).pluck(:uid)
  end

  test "a big folder is filled in from its newest mail, a batch per sync" do
    imap = FakeImap.new(uids: (1..5).to_a, messages: (1..5).map { |uid| fetch_data(uid, mail_with_id("m-#{uid}").to_s) })

    stub_const(ImapSyncService, :BACKFILL_BATCH, 2) do
      @service.send(:fetch_recent_emails, imap, "Projects", 50)
      assert_equal [ 4, 5 ], @account.messages.where(folder: "Projects").order(:uid).pluck(:uid)

      @service.send(:fetch_recent_emails, imap, "Projects", 50)
      assert_equal [ 2, 3, 4, 5 ], @account.messages.where(folder: "Projects").order(:uid).pluck(:uid)
    end
  end

  test "a very big folder only gets its recent mail" do
    imap = FakeImap.new(uids: (1..5).to_a, recent_uids: [ 5 ], messages: (1..5).map { |uid| fetch_data(uid, mail_with_id("m-#{uid}").to_s) })

    stub_const(ImapSyncService, :FULL_SYNC_MAX, 3) do
      @service.send(:fetch_recent_emails, imap, "Old archive", 50)
    end

    assert_equal [ 5 ], @account.messages.where(folder: "Old archive").pluck(:uid)
  end

  test "mail moved here stays while the server moves it, and keeps its place once it has" do
    incoming_message.send(:save_email, fetch_data(7, mail_with_id("moved-7").to_s), "INBOX")
    moved = @account.messages.find_by!(message_id: "moved-7@example.com")
    assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "move_to_folder", 7, "INBOX", "Projects" ]) do
      moved.move_to_folder!("Projects")
    end

    # A sync before the server has moved it, and one after, when it has a new UID there
    @service.send(:fetch_recent_emails, FakeImap.new(uids: [ 3 ], messages: [ fetch_data(3, mail_with_id("other-3").to_s) ]), "Projects", 50)
    assert_nil moved.reload.uid
    @service.send(:fetch_recent_emails, FakeImap.new(uids: [ 3, 4 ], messages: [ fetch_data(4, mail_with_id("moved-7").to_s) ]), "Projects", 50)
    assert_equal [ "Projects", 4 ], [ moved.reload.folder, moved.uid ]
  end

  test "trashed mail isn't new mail to the folder it left while the server still has it there" do
    3.times { |n| incoming_message.send(:save_email, fetch_data(7 + n, mail_with_id("trashed-#{7 + n}").to_s), "INBOX") }
    trashed = @account.messages.where(message_id: %w[trashed-7@example.com trashed-8@example.com])
    trashed.each(&:move_to_trash!)
    still_there = FakeImap.new(uids: [ 7, 8, 9 ], messages: [ 7, 8, 9 ].map { |uid| fetch_data(uid, mail_with_id("trashed-#{uid}").to_s) })

    # The inbox syncs before the server has moved them: they stay in the trash, and only there
    @service.send(:fetch_recent_emails, still_there, "INBOX", 50)

    assert_equal [ [ "INBOX", 9 ], [ "Trash", nil ], [ "Trash", nil ] ],
      @account.messages.where("message_id LIKE 'trashed-%'").order(:folder, :message_id).pluck(:folder, :uid)

    # The server never moved them after all: the inbox has them again
    travel Mails::IncomingMessage::AWAITING_MOVE + 1.minute do
      @service.send(:fetch_recent_emails, still_there, "INBOX", 50)
    end
    assert_equal [ 7, 8, 9 ], @account.messages.where(folder: "INBOX").where("message_id LIKE 'trashed-%'").order(:uid).pluck(:uid)
  end

  test "mail filed in a folder, or restored from the trash, isn't new mail to the folder it left either" do
    incoming_message.send(:save_email, fetch_data(7, mail_with_id("filed-7").to_s), "INBOX")
    filed = @account.messages.find_by!(message_id: "filed-7@example.com")
    filed.move_to_folder!("Projects")
    @service.send(:fetch_recent_emails, FakeImap.new(uids: [ 7 ], messages: [ fetch_data(7, mail_with_id("filed-7").to_s) ]), "INBOX", 50)
    assert_equal [ "Projects" ], @account.messages.where(message_id: "filed-7@example.com").pluck(:folder)

    incoming_message.send(:save_email, fetch_data(3, mail_with_id("restored-3").to_s), "Trash")
    restored = @account.messages.find_by!(message_id: "restored-3@example.com")
    restored.move_to_folder!("INBOX", on_server: false)
    @service.send(:fetch_recent_emails, FakeImap.new(uids: [ 3 ], messages: [ fetch_data(3, mail_with_id("restored-3").to_s) ]), "Trash", 50)
    assert_equal [ "INBOX" ], @account.messages.where(message_id: "restored-3@example.com").pluck(:folder)
  end

  test "mail sent to yourself from here arrives in the inbox, though its sent copy has no UID yet" do
    @account.messages.create!(message_id: "self-1@example.com", folder: "Sent", subject: "To myself", from_address: "me@example.com", sent_at: Time.current)

    incoming_message.send(:save_email, fetch_data(5, mail_with_id("self-1").to_s), "INBOX")

    assert_equal [ "INBOX", "Sent" ], @account.messages.where(message_id: "self-1@example.com").order(:folder).pluck(:folder)
  end

  # --- Archived mail ------------------------------------------------------------
  # Mail archived here keeps its place in the folder it was archived from, flagged
  # archived, while the server moves it to the archive folder.

  test "archived mail that another mail program moved back to its folder is there again" do
    @account.update!(archive_folder: "Archive", synced_folders: %w[INBOX Sent Archive].to_json)
    incoming_message.send(:save_email, fetch_data(7, mail_with_id("back-7").to_s), "INBOX")
    archived = @account.messages.find_by!(message_id: "back-7@example.com")
    archived.update!(archived: true)

    # The server hasn't moved it yet: it's in the inbox under the UID it had
    @service.send(:fetch_recent_emails, FakeImap.new(uids: [ 7 ], messages: [ fetch_data(7, mail_with_id("back-7").to_s) ]), "INBOX", 50)
    assert archived.reload.archived?

    # Moved to the archive, and by another mail program back to the inbox, where it got a new UID
    @service.send(:fetch_recent_emails, FakeImap.new(uids: [], messages: []), "INBOX", 50)
    assert archived.reload.archived?
    @service.send(:fetch_recent_emails, FakeImap.new(uids: [ 9 ], messages: [ fetch_data(9, mail_with_id("back-7").to_s) ]), "INBOX", 50)

    assert_equal [ false, 9, "INBOX" ], archived.reload.values_at(:archived, :uid, :folder)
    assert_includes @account.messages.inbox.not_archived, archived
    assert_equal 1, @account.messages.where(message_id: "back-7@example.com").count
  end

  test "mail archived on an account without an archive folder stays archived, whatever the server says" do
    incoming_message.send(:save_email, fetch_data(7, mail_with_id("flagged-7").to_s), "INBOX")
    archived = @account.messages.find_by!(message_id: "flagged-7@example.com")
    archived.update!(archived: true)

    @service.send(:fetch_recent_emails, FakeImap.new(uids: [ 9 ], messages: [ fetch_data(9, mail_with_id("flagged-7").to_s) ]), "INBOX", 50)

    assert_equal [ true, 9 ], archived.reload.values_at(:archived, :uid)
  end

  test "archived mail that had no UID yet stays archived when the sync gives it one" do
    @account.update!(archive_folder: "Archive")
    archived = @account.messages.create!(message_id: "pending-7@example.com", folder: "INBOX", archived: true, subject: "pending-7", from_address: "ann@example.com", to_addresses: "[]", sent_at: Time.current)

    @service.send(:fetch_recent_emails, FakeImap.new(uids: [ 9 ], messages: [ fetch_data(9, mail_with_id("pending-7").to_s) ]), "INBOX", 50)

    assert_equal [ true, 9 ], archived.reload.values_at(:archived, :uid)
  end

  # A server without a trash deletes trashed mail, and it's kept here for 30 days

  test "mail restored after the server deleted it stays, in the inbox and through the next sync" do
    incoming_message.send(:save_email, fetch_data(7, mail_with_id("restored-7").to_s), "INBOX")
    restored = @account.messages.find_by!(message_id: "restored-7@example.com")
    server = FakeImapServer.new

    connect_to_imap(server) { perform_enqueued_jobs(only: ImapSyncJob) { @account.trash([ restored ]) } }
    assert_equal [ [ 7 ] ], server.expunged
    @account.restore([ restored.reload ])

    @service.send(:fetch_recent_emails, FakeImap.new(uids: [ 3 ], messages: [ fetch_data(3, mail_with_id("other-3").to_s) ]), "INBOX", 50)

    assert Mails::Message.exists?(restored.id), "the restored mail is gone"
    assert_includes @account.messages.inbox, restored
    assert_nil restored.reload.uid
  end

  test "mail restored before the server deleted it gets its UID again from the next sync" do
    incoming_message.send(:save_email, fetch_data(7, mail_with_id("restored-7").to_s), "INBOX")
    restored = @account.messages.find_by!(message_id: "restored-7@example.com")

    @account.trash([ restored ])
    @account.restore([ restored.reload ])
    @service.send(:fetch_recent_emails, FakeImap.new(uids: [ 7 ], messages: [ fetch_data(7, mail_with_id("restored-7").to_s) ]), "INBOX", 50)

    assert_equal [ "INBOX", 7, false ], restored.reload.values_at(:folder, :uid, :trashed)
    assert_equal 1, @account.messages.where(message_id: "restored-7@example.com").count
  end

  test "mail that left another folder on the server is removed there" do
    incoming_message.send(:save_email, fetch_data(1, mail_with_id("gone-1").to_s), "Projects")
    incoming_message.send(:save_email, fetch_data(2, mail_with_id("kept-2").to_s), "Projects")
    imap = FakeImap.new(uids: [ 2 ], messages: [ fetch_data(2, mail_with_id("kept-2").to_s) ])

    @service.send(:fetch_recent_emails, imap, "Projects", 50)

    assert_equal [ "kept-2@example.com" ], @account.messages.where(folder: "Projects").pluck(:message_id)
  end

  # --- IMAP Keywords, Labels & PERMANENTFLAGS ---------------------------------

  test "sync imports custom keywords as conversation labels and ignores system flags, unknown $-keywords and non-label mail-client keywords" do
    raw = mail_with_id("kw-1").to_s
    flags = [
      :Seen, :Flagged, :Answered, :Draft, :Deleted, :Recent,
      "$Junk", "$NotJunk", "$Forwarded", "$MDNSent",
      "$MailFlagBit0", "$MailFlagBit1", "$MailFlagBit2",
      "$Phishing", "$NotPhishing", "$Important", "$label1", "$HasAttachment", "$Muted", "$CustomClientFlag",
      "NonJunk", "Junk", "NotJunk", "Forwarded", "MDNSent",
      "Urgent", "Project-X"
    ]

    incoming_message.send(:save_email, fetch_data(41, raw, flags: flags), "INBOX")

    email = @account.messages.find_by!(message_id: "kw-1@example.com")
    assert email.read?
    assert email.starred?
    assert_equal [ "Project-X", "Urgent" ], email.labels.pluck(:name)
    assert_nil email.note_status
  end

  test "sync does not duplicate a readable Dobase label when its IMAP atom comes back from the server" do
    raw = mail_with_id("kw-readable").to_s
    incoming_message.send(:save_email, fetch_data(42, raw), "INBOX")
    email = @account.messages.find_by!(message_id: "kw-readable@example.com")
    @account.add_label(email, "Needs review")

    # Resync with the IMAP atom form (even lowercased by server)
    incoming_message.send(:save_email, fetch_data(42, raw, flags: [ :Seen, "needs_review" ]), "INBOX")

    assert_equal [ "Needs review" ], email.labels.pluck(:name)
  end

  test "sync reads status keywords as conversation status when Dobase has no note status, without overwriting a Dobase note status" do
    raw = mail_with_id("kw-status").to_s
    incoming_message.send(:save_email, fetch_data(43, raw, flags: [ :Seen, "$WachtOpOns" ]), "INBOX")

    email = @account.messages.find_by!(message_id: "kw-status@example.com")
    assert_equal "waiting_on_us", email.note_status
    assert_empty email.labels

    # Another client changes the IMAP keyword to $WachtOpAnder while Dobase still has no note status
    incoming_message.send(:save_email, fetch_data(43, raw, flags: [ :Seen, "$WachtOpAnder" ]), "INBOX")
    assert_equal "waiting_on_other", email.note_status

    # Another client removes the status keyword completely while Dobase has no note status: synced status is cleared
    incoming_message.send(:save_email, fetch_data(43, raw, flags: [ :Seen ]), "INBOX")
    assert_nil email.note_status
    assert_nil email.synced_status
    assert_not @account.thread_statuses.where(thread_key: email.thread_key).exists?

    # Re-synced when server carries $WachtOpOns again
    incoming_message.send(:save_email, fetch_data(43, raw, flags: [ :Seen, "$WachtOpOns" ]), "INBOX")
    assert_equal "waiting_on_us", email.note_status

    # Once Dobase has a note status, an older IMAP status keyword does not overwrite it
    @account.notes.create!(thread_key: email.thread_key, user: users(:one), body: "Finished", status: "done")
    incoming_message.send(:save_email, fetch_data(43, raw, flags: [ :Seen, "$Opgepakt" ]), "INBOX")
    assert_equal "done", email.note_status
  end

  test "removing a label tombstones it so a sync before the IMAP job does not bring it back, and clears the tombstone once gone on server" do
    raw = mail_with_id("tombstone-label").to_s
    server = FakeImapServer.new(
      folders: [ "INBOX" ],
      messages: { [ "INBOX", 60 ] => raw },
      flags: { [ "INBOX", 60 ] => [ :Seen, "Urgent" ] }
    )

    connect_to_imap(server) { @service.sync_inbox(limit: 50) }
    email = @account.messages.find_by!(message_id: "tombstone-label@example.com")
    assert_equal [ "Urgent" ], email.labels.pluck(:name)

    # Remove label in Dobase without running the ImapSyncJob yet
    @account.remove_label(email, "Urgent")
    assert_empty email.labels
    assert_equal 1, @account.labels.removed.where(thread_key: email.thread_key, name: "Urgent").count

    # Sync runs BEFORE the -FLAGS job: server still has "Urgent", label must stay gone and tombstone stays
    connect_to_imap(server) { ImapSyncService.new(@account).sync_inbox(limit: 50) }
    assert_empty email.labels
    assert_equal 1, @account.labels.removed.where(thread_key: email.thread_key, name: "Urgent").count

    # Now the -FLAGS job runs against the fake IMAP server
    connect_to_imap(server) { perform_enqueued_jobs(only: ImapSyncJob) }
    assert_includes server.stored, [ [ 60 ], "-FLAGS", [ "Urgent" ] ]

    # Next sync sees "Urgent" is gone from server: label stays gone and tombstone is deleted
    connect_to_imap(server) { ImapSyncService.new(@account).sync_inbox(limit: 50) }
    assert_empty email.labels
    assert_empty @account.labels.removed.where(thread_key: email.thread_key)

    # If another client later adds "Urgent" again, it imports normally now that the tombstone is gone
    server.uid_store([ 60 ], "+FLAGS", [ "Urgent" ])
    connect_to_imap(server) { ImapSyncService.new(@account).sync_inbox(limit: 50) }
    assert_equal [ "Urgent" ], email.labels.pluck(:name)
  end

  test "removing or changing a status in Dobase tombstones the old status keyword until the server drops it" do
    raw = mail_with_id("tombstone-status").to_s
    server = FakeImapServer.new(
      folders: [ "INBOX" ],
      messages: { [ "INBOX", 61 ] => raw },
      flags: { [ "INBOX", 61 ] => [ :Seen, "$Opgepakt" ] }
    )

    connect_to_imap(server) { @service.sync_inbox(limit: 50) }
    email = @account.messages.find_by!(message_id: "tombstone-status@example.com")
    assert_equal "picked_up", email.note_status

    # Change status via note, then delete that note BEFORE the IMAP job runs
    done_note = @account.notes.create!(thread_key: email.thread_key, user: users(:one), body: "Done", status: "done")
    done_note.destroy!
    assert_nil email.note_status

    # Sync BEFORE the jobs run: server still carries $Opgepakt, status must NOT revert to picked_up
    connect_to_imap(server) { ImapSyncService.new(@account).sync_inbox(limit: 50) }
    assert_nil email.note_status
    assert_includes @account.thread_statuses.find_by!(thread_key: email.thread_key).removed_statuses, "picked_up"

    # Jobs run and remove the old status keywords on server
    connect_to_imap(server) { perform_enqueued_jobs(only: ImapSyncJob) }

    # Next sync sees no status keyword on server and clears the tombstone row completely
    connect_to_imap(server) { ImapSyncService.new(@account).sync_inbox(limit: 50) }
    assert_nil email.note_status
    assert_not @account.thread_statuses.where(thread_key: email.thread_key).exists?
  end

  test "syncing thread keywords across multiple folders, missing UIDs and archived messages uses one job and one IMAP connection" do
    @account.update!(archive_folder: "Archive", synced_folders: %w[INBOX Sent Receipts Archive].to_json)
    thread_key = "multi-folder-thread"

    inbox_msg = @account.messages.create!(message_id: "mf-inbox@example.com", thread_id: thread_key, folder: "INBOX", uid: 201, from_address: "a@example.com", sent_at: 4.hours.ago)
    @account.messages.create!(message_id: "mf-sent@example.com", thread_id: thread_key, folder: "Sent", uid: 301, from_address: @account.email_address, sent_at: 3.hours.ago)
    @account.messages.create!(message_id: "mf-nouid-1@example.com", thread_id: thread_key, folder: "Receipts", uid: nil, from_address: "a@example.com", sent_at: 2.hours.ago)
    @account.messages.create!(message_id: "mf-nouid-2@example.com", thread_id: thread_key, folder: "Receipts", uid: nil, from_address: "a@example.com", sent_at: 90.minutes.ago)
    @account.messages.create!(message_id: "mf-arch-1@example.com", thread_id: thread_key, folder: "INBOX", uid: 202, archived: true, from_address: "a@example.com", sent_at: 1.hour.ago)
    @account.messages.create!(message_id: "mf-arch-2@example.com", thread_id: thread_key, folder: "INBOX", uid: 203, archived: true, from_address: "a@example.com", sent_at: 30.minutes.ago)

    server = FakeImapServer.new(
      folders: [ "INBOX", [ "Sent Messages", :Sent ], "Receipts", "Archive" ],
      message_ids: {
        [ "Receipts", "<mf-nouid-1@example.com>" ] => [ 401 ],
        [ "Receipts", "<mf-nouid-2@example.com>" ] => [ 402 ],
        [ "Archive", "<mf-arch-1@example.com>" ] => [ 501 ],
        [ "Archive", "<mf-arch-2@example.com>" ] => [ 502 ]
      }
    )

    assert_enqueued_jobs 1, only: ImapSyncJob do
      @account.add_label(inbox_msg, "Project Alpha")
    end

    connect_to_imap(server) { perform_enqueued_jobs(only: ImapSyncJob) }

    assert_equal 1, server.tried_logins.size
    assert_equal 1, server.lists
    assert_equal "INBOX", server.selected.first
    assert_equal [ "INBOX", "Sent Messages", "Receipts", "Archive" ].sort, server.selected.sort
    assert_includes server.stored, [ [ 201 ], "+FLAGS", [ "Project_Alpha" ] ]
    assert_includes server.stored, [ [ 301 ], "+FLAGS", [ "Project_Alpha" ] ]
    assert_includes server.stored, [ [ 401, 402 ], "+FLAGS", [ "Project_Alpha" ] ]
    assert_includes server.stored, [ [ 501, 502 ], "+FLAGS", [ "Project_Alpha" ] ]
    assert server.stored.none? { |_, _, flags| flags.any? { |f| f == :Flagged || f.to_s.include?("Flagged") || f.to_s.include?("MailFlagBit") } }
  end

  test "supports_keywords is only determined when selecting INBOX and never flipped by other folders" do
    @account.update!(supports_keywords: true)
    server = FakeImapServer.new(
      folders: [ "INBOX", [ "Sent Messages", :Sent ], "Receipts" ],
      permanent_flags: {
        "INBOX" => [ :Seen, :Answered, :Flagged, :Deleted, :Draft, :* ],
        "Sent Messages" => [ :Seen, :Answered, :Flagged, :Deleted, :Draft ],
        "Receipts" => [ :Seen, :Answered, :Flagged, :Deleted, :Draft ]
      }
    )

    connect_to_imap(server) do
      @service.sync_sent(limit: 10)
      @service.sync_folder("Receipts", limit: 10)
      @service.update_keywords([ 102 ], add: [ "Urgent" ], folder: "Receipts")
    end

    assert_equal true, @account.reload.supports_keywords

    # Selecting INBOX without \* DOES update supports_keywords to false
    inbox_without = FakeImapServer.new(
      folders: [ "INBOX" ],
      permanent_flags: { "INBOX" => [ :Seen, :Answered, :Flagged, :Deleted, :Draft ] }
    )
    connect_to_imap(inbox_without) { @service.sync_inbox(limit: 10) }
    assert_equal false, @account.reload.supports_keywords
  end

  test "status keyword switch removes old status keyword and adds new one without touching Flagged" do
    message = mails_messages(:inbox_read)
    server = FakeImapServer.new(folders: [ "INBOX", "Sent" ])

    connect_to_imap(server) do
      perform_enqueued_jobs(only: ImapSyncJob) do
        @account.notes.create!(thread_key: message.thread_key, user: users(:one), body: "On it", status: "picked_up")
      end
      assert_includes server.stored, [ [ 102 ], "+FLAGS", [ "$Opgepakt" ] ]
      assert_includes server.stored, [ [ 104 ], "+FLAGS", [ "$Opgepakt" ] ]
      assert server.stored.none? { |_, _, flags| flags.any? { |f| f == :Flagged || f.to_s.include?("Flagged") || f.to_s.include?("MailFlagBit") } }

      server.stored.clear

      perform_enqueued_jobs(only: ImapSyncJob) do
        @account.notes.create!(thread_key: message.thread_key, user: users(:one), body: "All set", status: "done")
      end
      assert_includes server.stored, [ [ 102 ], "-FLAGS", [ "$Opgepakt" ] ]
      assert_includes server.stored, [ [ 102 ], "+FLAGS", [ "$Klaar" ] ]
      assert_includes server.stored, [ [ 104 ], "-FLAGS", [ "$Opgepakt" ] ]
      assert_includes server.stored, [ [ 104 ], "+FLAGS", [ "$Klaar" ] ]
      assert server.stored.none? { |_, _, flags| flags.any? { |f| f == :Flagged || f.to_s.include?("Flagged") || f.to_s.include?("MailFlagBit") } }

      server.stored.clear

      # Clearing status with "none" removes all four status keywords without adding any new keyword
      perform_enqueued_jobs(only: ImapSyncJob) do
        @account.notes.create!(thread_key: message.thread_key, user: users(:one), body: "Cleared", status: "none")
      end
      all_status_keywords = Mails::Label::STATUS_KEYWORDS.values
      assert_includes server.stored, [ [ 102 ], "-FLAGS", all_status_keywords ]
      assert_includes server.stored, [ [ 104 ], "-FLAGS", all_status_keywords ]
      assert server.stored.none? { |_, op, _| op == "+FLAGS" }
      assert server.stored.none? { |_, _, flags| flags.any? { |f| f == :Flagged || f.to_s.include?("Flagged") || f.to_s.include?("MailFlagBit") } }
    end
  end

  test "PERMANENTFLAGS records supports_keywords and writes nothing to a server without wildcard" do
    server_without = FakeImapServer.new(
      folders: [ "INBOX" ],
      permanent_flags: [ :Seen, :Answered, :Flagged, :Deleted, :Draft ]
    )
    assert_nil @account.supports_keywords

    connect_to_imap(server_without) do
      @service.update_keywords([ 102 ], add: [ "Urgent" ], folder: "INBOX")
    end

    assert_equal false, @account.reload.supports_keywords
    assert_empty server_without.stored

    # Once recorded as false, update_keywords doesn't even select a folder
    server_again = FakeImapServer.new(folders: [ "INBOX" ])
    connect_to_imap(server_again) do
      @service.update_keywords([ 102 ], add: [ "Urgent" ], folder: "INBOX")
      @service.update_keywords_by_message_id("<msg-002@example.com>", add: [ "Urgent" ], folder: "INBOX")
    end
    assert_empty server_again.selected
    assert_empty server_again.stored

    # A server that advertises \* updates supports_keywords to true on sync
    server_with = FakeImapServer.new(
      folders: [ "INBOX" ],
      permanent_flags: [ :Seen, :Answered, :Flagged, :Deleted, :Draft, :* ]
    )
    connect_to_imap(server_with) { @service.sync_inbox(limit: 10) }
    assert_equal true, @account.reload.supports_keywords
  end

  test "label survives moving a message and resyncing from IMAP" do
    raw = mail_with_id("move-label").to_s
    incoming_message.send(:save_email, fetch_data(50, raw, flags: [ :Seen ]), "INBOX")
    email = @account.messages.find_by!(message_id: "move-label@example.com")
    @account.add_label(email, "Tax 2026")

    # Move the message to Receipts (uid becomes nil until next sync)
    email.move_to_folder!("Receipts", on_server: false)
    assert_nil email.reload.uid
    assert_equal [ "Tax 2026" ], email.labels.pluck(:name)

    # Keyword update after move finds the message by Message-ID in Receipts
    server = FakeImapServer.new(
      folders: [ "INBOX", "Receipts" ],
      message_ids: { [ "Receipts", "<move-label@example.com>" ] => [ 77 ] }
    )
    connect_to_imap(server) do
      perform_enqueued_jobs(only: ImapSyncJob) do
        @account.add_label(email, "Audited")
      end
    end
    assert_includes server.stored, [ [ 77 ], "+FLAGS", [ "Audited" ] ]

    # Resync in Receipts with server UID 77 keeps both labels without duplication
    incoming_message.send(:save_email, fetch_data(77, raw, flags: [ :Seen, "Tax_2026", "Audited" ]), "Receipts")
    assert_equal [ "Audited", "Tax 2026" ], email.reload.labels.pluck(:name)
  end

  private
    # Its folders are numbered for the second time: { folder => { uid => name of the mail } }
    def renumbered_server(message_ids: {}, **folders)
      FakeImapServer.new(folders: [ "INBOX", *folders.keys ], uid_validities: folders.transform_values { 2 }, message_ids: message_ids,
        messages: folders.flat_map { |folder, mail| mail.map { |uid, id| [ [ folder, uid ], mail_with_id(id).to_s ] } }.to_h)
    end

    def save_in_projects(uid, id)
      incoming_message.send(:save_email, fetch_data(uid, mail_with_id(id).to_s), "Projects")
      @account.messages.find_by!(message_id: "#{id}@example.com", folder: "Projects")
    end

    def special_folder(folder, folders)
      mailboxes = folders.map { |name, *attributes| Net::IMAP::MailboxList.new(attributes, "/", name) }
      @service.send(:find_special_folder, mailboxes, folder)
    end

    class FakeImap
      attr_reader :fetched_attrs

      # recent_uids: what a SINCE search finds
      def initialize(uids:, messages:, recent_uids: uids)
        @uids = uids
        @recent_uids = recent_uids
        @messages = messages
      end

      def uid_search(criteria) = criteria.first == "SINCE" ? @recent_uids : @uids

      def uid_fetch(uids, attrs)
        @fetched_attrs = attrs
        @messages.select { |message| message.attr["UID"].in?(uids) }
      end
    end

    def mail_with_id(id)
      Mail.new(from: "ann@example.com", to: "me@example.com", subject: id, message_id: "<#{id}@example.com>", body: "Hello")
    end

    # A message as net-imap hands it over: bytes, without an encoding. Without a content type
    # it has no Content-Type header at all.
    def one_part_mail(content_type, body, transfer_encoding: "8bit", id: "one-part")
      headers = [ "From: Ann <ann@example.com>", "To: me@example.com", "Subject: Koffie", "Message-ID: <#{id}@example.com>", "MIME-Version: 1.0" ]
      headers += [ "Content-Type: #{content_type}", "Content-Transfer-Encoding: #{transfer_encoding}" ] if content_type
      "#{headers.join("\r\n")}\r\n\r\n".b + body.b
    end

    def report_mail
      Mail.new do
        from "Ann <ann@example.com>"
        to "me@example.com"
        subject "Report"
        message_id "<report-9@example.com>"
        text_part { body "See the numbers attached." }
        add_file filename: "café.pdf", content: "%PDF-1.4 numbers"
      end
    end

  def incoming_message
    @incoming_message ||= Mails::IncomingMessage.new(@account)
  end

  # to and cc: [mailbox, host] pairs, as the server lists them in the envelope
  def fetch_data(uid, raw, from_name: "Ann", message_id: "<#{Mail.new(raw).message_id}>", to: [ %w[me example.com] ], cc: nil, flags: [])
      to, cc = [ to, cc ].map { |addresses| addresses&.map { |mailbox, host, name = nil| Net::IMAP::Address.new(name, nil, mailbox, host) } }
      envelope = Net::IMAP::Envelope.new(
        nil, Mail.new(raw).subject || "Test", [ Net::IMAP::Address.new(from_name, nil, "ann", "example.com") ], nil, nil,
        to, cc, nil, nil, message_id
      )
      Net::IMAP::FetchData.new(1, { "UID" => uid, "ENVELOPE" => envelope, "FLAGS" => flags, "INTERNALDATE" => Time.current, "BODY[]" => raw })
    end

    def reconcile(folder, server_uids)
      @service.send(:reconcile_local_messages, folder, server_uids)
    end

    def reconcilable_inbox_ids
      @account.messages.where(folder: "INBOX", trashed: false, archived: false, draft: false).where.not(uid: nil)
    end
end
