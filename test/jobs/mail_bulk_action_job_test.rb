# frozen_string_literal: true

require "test_helper"

class MailBulkActionJobTest < ActiveJob::TestCase
  include ActionCable::TestHelper

  setup do
    @user = users(:one)
    @tool = tools(:my_mail)
    @account = mails_accounts(:primary)
    @account.update!(synced_folders: %w[INBOX Sent Receipts Junk Trash].to_json)
  end

  test "archives every message in a folder and announces the change" do
    receipts = 3.times.map do |i|
      @account.messages.create!(
        message_id: "<receipt-#{i}@example.com>",
        folder: "Receipts",
        subject: "Receipt #{i}",
        from_address: "billing@stripe.com",
        uid: 300 + i,
        sent_at: i.hours.ago
      )
    end
    inbox_msg = mails_messages(:inbox_unread)

    assert_broadcasts(PresenceChannel.broadcasting_for(@tool), 1) do
      MailBulkActionJob.perform_now(@account.id, "archive", folder: "Receipts", user_id: @user.id)
    end

    assert receipts.all? { |m| m.reload.archived? }
    assert_not inbox_msg.reload.archived?
    assert_equal 3, Event.where(tool: @tool, kind: "mail.archived").count
  end

  test "acts on every message matching a search query including conversations" do
    root = @account.messages.create!(
      message_id: "<stripe-root@example.com>",
      thread_id: "thread-stripe",
      folder: "Receipts",
      subject: "March invoice",
      from_address: "billing@stripe.com",
      has_attachments: true,
      sent_at: 2.days.ago
    )
    reply = @account.messages.create!(
      message_id: "<stripe-reply@example.com>",
      thread_id: "thread-stripe",
      folder: "Receipts",
      subject: "Re: March invoice",
      from_address: @account.email_address,
      has_attachments: false,
      sent_at: 1.day.ago
    )
    unrelated = @account.messages.create!(
      message_id: "<other@example.com>",
      folder: "Receipts",
      subject: "Newsletter",
      from_address: "news@other.example",
      has_attachments: false,
      sent_at: 1.day.ago
    )

    MailBulkActionJob.perform_now(@account.id, "trash", query: "from:stripe has:attachment", in_folder: "all", user_id: @user.id)

    assert root.reload.trashed?
    assert reply.reload.trashed?
    assert_not unrelated.reload.trashed?
  end

  test "supports mark_read, mark_unread, star, unstar, move_to_folder, restore, delete, junk, not_junk, unarchive" do
    msg = @account.messages.create!(
      message_id: "<ops@example.com>",
      folder: "Receipts",
      subject: "Ops",
      from_address: "ops@example.com",
      read: false,
      starred: false,
      uid: 410,
      sent_at: Time.current
    )

    assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "mark_as_read", [ 410 ], "Receipts" ]) do
      MailBulkActionJob.perform_now(@account.id, "mark_read", folder: "Receipts", user_id: @user.id)
    end
    assert msg.reload.read?

    MailBulkActionJob.perform_now(@account.id, "mark_unread", folder: "Receipts", user_id: @user.id)
    assert_not msg.reload.read?

    MailBulkActionJob.perform_now(@account.id, "star", folder: "Receipts", user_id: @user.id)
    assert msg.reload.starred?

    MailBulkActionJob.perform_now(@account.id, "unstar", folder: "Receipts", user_id: @user.id)
    assert_not msg.reload.starred?

    MailBulkActionJob.perform_now(@account.id, "move_to_folder", folder: "Receipts", target_folder: "INBOX", user_id: @user.id)
    assert_equal "INBOX", msg.reload.folder

    MailBulkActionJob.perform_now(@account.id, "junk", query: "from:ops@example.com", in_folder: "inbox", user_id: @user.id)
    assert_equal Mails::Account::JUNK, msg.reload.folder

    MailBulkActionJob.perform_now(@account.id, "not_junk", folder: "junk", user_id: @user.id)
    assert_equal "INBOX", msg.reload.folder

    MailBulkActionJob.perform_now(@account.id, "archive", query: "from:ops@example.com", in_folder: "inbox", user_id: @user.id)
    assert msg.reload.archived?

    MailBulkActionJob.perform_now(@account.id, "unarchive", query: "from:ops@example.com", in_folder: "archive", user_id: @user.id)
    assert_not msg.reload.archived?

    MailBulkActionJob.perform_now(@account.id, "trash", query: "from:ops@example.com", in_folder: "inbox", user_id: @user.id)
    assert msg.reload.trashed?

    MailBulkActionJob.perform_now(@account.id, "restore", query: "from:ops@example.com", in_folder: "trash", user_id: @user.id)
    assert_not msg.reload.trashed?

    MailBulkActionJob.perform_now(@account.id, "trash", query: "from:ops@example.com", in_folder: "inbox", user_id: @user.id)
    assert_difference "Mails::Message.count", -1 do
      MailBulkActionJob.perform_now(@account.id, "delete", query: "from:ops@example.com", in_folder: "trash", user_id: @user.id)
    end
  end

  test "queues one ImapSyncJob per folder per batch for archive, move, junk, not_junk and star, keeping Message-ID for messages without UID" do
    @account.update!(archive_folder: "Archive", synced_folders: %w[INBOX Sent Receipts Archive Clients Junk Trash].to_json)
    m1 = @account.messages.create!(message_id: "<b1@example.com>", folder: "Receipts", uid: 501, subject: "Batch 1", from_address: "batch@example.com", sent_at: 3.hours.ago)
    m2 = @account.messages.create!(message_id: "<b2@example.com>", folder: "Receipts", uid: 502, subject: "Batch 2", from_address: "batch@example.com", sent_at: 2.hours.ago)
    m3 = @account.messages.create!(message_id: "<b3@example.com>", folder: "Clients", uid: 601, subject: "Batch 3", from_address: "batch@example.com", sent_at: 1.hour.ago)
    no_uid = @account.messages.create!(message_id: "<b-nouid@example.com>", folder: "Receipts", uid: nil, subject: "Batch 4", from_address: "batch@example.com", sent_at: 30.minutes.ago)

    # star: 2 UID-list jobs (Receipts + Clients) + 1 Message-ID job (no_uid) = 3 jobs, not 4
    clear_enqueued_jobs
    assert_enqueued_jobs 3, only: ImapSyncJob do
      MailBulkActionJob.perform_now(@account.id, "star", query: "from:batch@example.com", in_folder: "all", user_id: @user.id)
    end
    assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "set_starred", [ 501, 502 ], "Receipts", true ])
    assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "set_starred", [ 601 ], "Clients", true ])
    assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "set_flag_by_message_id", nil, "Receipts", "Flagged", true, "<b-nouid@example.com>" ])

    # archive: 2 UID-list jobs + 1 Message-ID job = 3 jobs
    clear_enqueued_jobs
    assert_enqueued_jobs 3, only: ImapSyncJob do
      MailBulkActionJob.perform_now(@account.id, "archive", query: "from:batch@example.com", in_folder: "all", user_id: @user.id)
    end
    assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "move_to_folder", [ 501, 502 ], "Receipts", "Archive" ])
    assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "move_to_folder", [ 601 ], "Clients", "Archive" ])
    assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "move_to_folder_by_message_id", nil, "Receipts", "Archive", "<b-nouid@example.com>" ])

    # Reset archived state and test move_to_folder: 2 UID-list jobs + 1 Message-ID job = 3 jobs
    [ m1, m2, m3, no_uid ].each { |m| m.reload.update!(archived: false) }
    clear_enqueued_jobs
    assert_enqueued_jobs 3, only: ImapSyncJob do
      MailBulkActionJob.perform_now(@account.id, "move_to_folder", query: "from:batch@example.com", in_folder: "all", target_folder: "INBOX", user_id: @user.id)
    end
    assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "move_to_folder", [ 501, 502 ], "Receipts", "INBOX" ])
    assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "move_to_folder", [ 601 ], "Clients", "INBOX" ])
    assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "move_to_folder_by_message_id", nil, "Receipts", "INBOX", "<b-nouid@example.com>" ])

    # junk: restore UIDs on m1..m3 (now in INBOX), keep no_uid without UID -> 1 UID-list job + 1 Message-ID job = 2 jobs
    m1.update!(uid: 701)
    m2.update!(uid: 702)
    m3.update!(uid: 703)
    clear_enqueued_jobs
    assert_enqueued_jobs 2, only: ImapSyncJob do
      MailBulkActionJob.perform_now(@account.id, "junk", query: "from:batch@example.com", in_folder: "inbox", user_id: @user.id)
    end
    assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "move_to_folder", [ 701, 702, 703 ], "INBOX", "Junk" ])
    assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "move_to_folder_by_message_id", nil, "INBOX", "Junk", "<b-nouid@example.com>" ])

    # not_junk: restore UIDs on m1..m3 in Junk -> 1 UID-list job + 1 Message-ID job = 2 jobs
    m1.update!(uid: 801)
    m2.update!(uid: 802)
    m3.update!(uid: 803)
    clear_enqueued_jobs
    assert_enqueued_jobs 2, only: ImapSyncJob do
      MailBulkActionJob.perform_now(@account.id, "not_junk", folder: "junk", user_id: @user.id)
    end
    assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "move_to_folder", [ 801, 802, 803 ], "Junk", "INBOX" ])
    assert_enqueued_with(job: ImapSyncJob, args: [ @account.id, "move_to_folder_by_message_id", nil, "Junk", "INBOX", "<b-nouid@example.com>" ])
  end

  test "limits selection to ids up to max_id so mail arriving after the click is left alone" do
    before_click = @account.messages.create!(
      message_id: "<before@example.com>",
      thread_id: "thread-cutoff",
      folder: "Receipts",
      subject: "Earlier",
      from_address: "cutoff@example.com",
      sent_at: 2.hours.ago
    )
    cutoff = before_click.id
    after_click = @account.messages.create!(
      message_id: "<after@example.com>",
      thread_id: "thread-cutoff",
      folder: "Receipts",
      subject: "Arrived later",
      from_address: "cutoff@example.com",
      sent_at: 1.minute.ago
    )

    MailBulkActionJob.perform_now(@account.id, "archive", folder: "Receipts", user_id: @user.id, max_id: cutoff)

    assert before_click.reload.archived?
    assert_not after_click.reload.archived?

    before_click.update!(archived: false)
    MailBulkActionJob.perform_now(@account.id, "archive", query: "from:cutoff@example.com", in_folder: "all", user_id: @user.id, max_id: cutoff)

    assert before_click.reload.archived?
    assert_not after_click.reload.archived?
  end

  test "sets Current.access_token when access_token_id is passed so events record via the token" do
    token = @user.access_tokens.create!(name: "Claude", permission: "write", agent: true)
    msg = @account.messages.create!(
      message_id: "<via-token@example.com>",
      folder: "Receipts",
      subject: "Token bulk",
      from_address: "billing@stripe.com",
      sent_at: Time.current
    )

    MailBulkActionJob.perform_now(@account.id, "archive", folder: "Receipts", user_id: @user.id, access_token_id: token.id)

    assert msg.reload.archived?
    event = Event.where(tool: @tool, kind: "mail.archived", record_id: msg.id).last
    assert_equal token.id, event.access_token_id
    assert_equal "Claude", event.via
    assert event.agent?
  end

  test "returns without changing anything when the user no longer has access or the token was revoked" do
    msg = @account.messages.create!(
      message_id: "<no-access@example.com>",
      folder: "Receipts",
      subject: "Private",
      from_address: "billing@stripe.com",
      sent_at: Time.current
    )

    # Another user without access to the tool
    MailBulkActionJob.perform_now(@account.id, "archive", folder: "Receipts", user_id: users(:two).id)
    assert_not msg.reload.archived?

    # Collaborator removed before the job runs
    collaborator = @tool.collaborators.create!(user: users(:two), role: "collaborator")
    collaborator.destroy!
    MailBulkActionJob.perform_now(@account.id, "archive", folder: "Receipts", user_id: users(:two).id)
    assert_not msg.reload.archived?

    # Revoked token
    token = @user.access_tokens.create!(name: "Revoked", permission: "write")
    revoked_id = token.id
    token.destroy!
    MailBulkActionJob.perform_now(@account.id, "archive", folder: "Receipts", user_id: @user.id, access_token_id: revoked_id)
    assert_not msg.reload.archived?

    # No user at all
    MailBulkActionJob.perform_now(@account.id, "archive", folder: "Receipts")
    assert_not msg.reload.archived?
  end

  test "respects time_zone for date operators" do
    msg = @account.messages.create!(
      message_id: "<tz@example.com>",
      folder: "Receipts",
      subject: "Late night",
      from_address: "tz@example.com",
      sent_at: Time.utc(2026, 3, 15, 23, 30, 0)
    )

    MailBulkActionJob.perform_now(@account.id, "archive", query: "after:2026-03-16", in_folder: "Receipts", user_id: @user.id, time_zone: "Europe/Amsterdam")
    assert msg.reload.archived?
  end

  test "does nothing when folder is all without query or when query is empty" do
    inbox_msg = mails_messages(:inbox_unread)

    MailBulkActionJob.perform_now(@account.id, "archive", folder: "all", user_id: @user.id)
    MailBulkActionJob.perform_now(@account.id, "archive", query: "***", in_folder: "all", user_id: @user.id)

    assert_not inbox_msg.reload.archived?
  end
end
