# frozen_string_literal: true

require "test_helper"

class RemoveFolderMailJobTest < ActiveJob::TestCase
  include ActionCable::TestHelper

  setup do
    @user = users(:one)
    @tool = tools(:my_mail)
    @account = mails_accounts(:primary)
    @account.update!(synced_folders: %w[INBOX Sent].to_json)
  end

  test "the mail of a deleted folder is removed in batches, each said to be deleted" do
    receipts = 5.times.map { |index| receipt(index) }
    kept = mails_messages(:inbox_unread)

    assert_equal 5, @account.forget_folder("Receipts", by: @user, batch_size: 2)

    assert_not ::Mails::Message.where(id: receipts.map(&:id)).exists?
    assert ::Mails::Message.exists?(kept.id)
    events = Event.where(tool: @tool, kind: "mail.deleted").order(:id)
    assert_equal receipts.map(&:id).sort, events.map(&:record_id).sort
    assert_equal [ @user.id ], events.map(&:user_id).uniq
    assert_equal({ "from" => "billing@example.com", "subject" => "Receipt 0", "folder" => "Receipts" },
      events.find_by(record_id: receipts.first.id).data.slice("from", "subject", "folder"))
  end

  test "the job removes the folder's mail and tells the open pages" do
    receipts = 3.times.map { |index| receipt(index) }

    assert_broadcasts(PresenceChannel.broadcasting_for(@tool), 1) do
      RemoveFolderMailJob.perform_now(@account.id, "Receipts", @user.id)
    end

    assert_not ::Mails::Message.where(id: receipts.map(&:id)).exists?
    assert_equal 3, Event.where(tool: @tool, kind: "mail.deleted").count
  end

  test "mail trashed from the folder is removed without being said to be deleted again" do
    trashed = receipt(0)
    trashed.update!(trashed: true)

    RemoveFolderMailJob.perform_now(@account.id, "Receipts", @user.id)

    assert_not ::Mails::Message.exists?(trashed.id)
    assert_equal 0, Event.where(tool: @tool, kind: "mail.deleted").count
  end

  test "a folder the server has again is left alone" do
    @account.update!(synced_folders: %w[INBOX Sent Receipts].to_json)
    kept = receipt(0)

    assert_no_broadcasts(PresenceChannel.broadcasting_for(@tool)) do
      RemoveFolderMailJob.perform_now(@account.id, "Receipts", @user.id)
    end

    assert ::Mails::Message.exists?(kept.id)
  end

  test "an empty folder tells nobody" do
    assert_no_broadcasts(PresenceChannel.broadcasting_for(@tool)) do
      RemoveFolderMailJob.perform_now(@account.id, "Receipts", @user.id)
    end
  end

  private
    def receipt(index)
      @account.messages.create!(message_id: "<receipt-#{index}@example.com>", folder: "Receipts", subject: "Receipt #{index}",
        from_address: "billing@example.com", uid: 300 + index, sent_at: index.hours.ago)
    end
end
