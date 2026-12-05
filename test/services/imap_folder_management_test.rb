# frozen_string_literal: true

require "test_helper"

class ImapFolderManagementTest < ActiveSupport::TestCase
  include ActiveJob::TestHelper

  setup do
    @account = mails_accounts(:primary)
    @service = ImapSyncService.new(@account)
  end

  test "a folder is renamed on the server and its mail goes along" do
    @account.update!(synced_folders: %w[INBOX Sent Receipts].to_json)
    message = mails_messages(:inbox_read)
    message.update!(folder: "Receipts")
    server = FakeImapServer.new(folders: %w[INBOX Sent Receipts])

    connect_to_imap(server) { assert_equal "Invoices", @service.rename_folder("Receipts", "Invoices") }

    assert_equal [ %w[Receipts Invoices] ], server.renamed
    assert_equal "Invoices", message.reload.folder
    assert_equal %w[Invoices], @account.reload.custom_folders
  end

  test "a folder inside the inbox keeps the server's prefix when renamed" do
    @account.update!(synced_folders: %w[INBOX INBOX.Receipts].to_json, folder_prefix: "INBOX.")
    server = FakeImapServer.new(folders: %w[INBOX INBOX.Receipts], capabilities: %w[IMAP4REV1 NAMESPACE], namespace: "INBOX.", delimiter: ".")

    connect_to_imap(server) { assert_equal "INBOX.Invoices", @service.rename_folder("INBOX.Receipts", "Invoices") }

    assert_equal [ %w[INBOX.Receipts INBOX.Invoices] ], server.renamed
    assert_equal %w[INBOX.Invoices], @account.reload.custom_folders
  end

  test "a subfolder stays under its parent when renamed, and the mail of its own subfolders follows" do
    @account.update!(synced_folders: %w[INBOX Clients Clients/Acme Clients/Acme/2026].to_json)
    deeper = mails_messages(:inbox_read)
    deeper.update!(folder: "Clients/Acme/2026")
    server = FakeImapServer.new(folders: %w[INBOX Clients Clients/Acme Clients/Acme/2026])

    connect_to_imap(server) { assert_equal "Clients/Northwind", @service.rename_folder("Clients/Acme", "Northwind") }

    assert_equal [ %w[Clients/Acme Clients/Northwind] ], server.renamed
    assert_equal "Clients/Northwind/2026", deeper.reload.folder
    assert_equal %w[Clients Clients/Northwind Clients/Northwind/2026], @account.reload.custom_folders
  end

  test "the mail of a subfolder follows a parent with an underscore in its name" do
    @account.update!(synced_folders: %w[INBOX My_Folder My_Folder/2026 MyXFolder/2026].to_json)
    deeper = mails_messages(:inbox_read)
    deeper.update!(folder: "My_Folder/2026")
    lookalike = mails_messages(:inbox_unread)
    lookalike.update!(folder: "MyXFolder/2026")
    server = FakeImapServer.new(folders: %w[INBOX My_Folder My_Folder/2026 MyXFolder/2026])

    connect_to_imap(server) { assert_equal "Projects", @service.rename_folder("My_Folder", "Projects") }

    assert_equal "Projects/2026", deeper.reload.folder
    assert_equal "MyXFolder/2026", lookalike.reload.folder
  end

  test "a folder whose name differs only in case stays where it is" do
    @account.update!(synced_folders: %w[INBOX Clients clients clients/Acme Clients/Acme].to_json)
    other = mails_messages(:inbox_read)
    other.update!(folder: "clients/Acme")
    own = mails_messages(:inbox_unread)
    own.update!(folder: "Clients/Acme")
    server = FakeImapServer.new(folders: %w[INBOX Clients clients clients/Acme Clients/Acme])

    connect_to_imap(server) { assert_equal "Customers", @service.rename_folder("Clients", "Customers") }

    assert_equal "clients/Acme", other.reload.folder
    assert_equal "Customers/Acme", own.reload.folder
  end

  test "the mail page's own folders are never renamed or deleted" do
    @account.update!(synced_folders: %w[INBOX Sent Drafts Trash Junk Archive Receipts].to_json, archive_folder: "Archive")
    server = FakeImapServer.new(folders: %w[INBOX Sent Receipts])

    connect_to_imap(server) do
      %w[INBOX Sent Drafts Trash Junk Archive].each do |folder|
        assert_raises(ArgumentError) { @service.rename_folder(folder, "Other") }
        assert_raises(ArgumentError) { @service.delete_folder(folder) }
      end
      assert_raises(ArgumentError) { @service.rename_folder("Receipts", "Sent") }
    end

    assert_empty server.renamed
    assert_empty server.deleted
  end

  test "a folder is deleted on the server and leaves the list at once, its mail here in the background" do
    @account.update!(synced_folders: %w[INBOX Receipts].to_json)
    message = mails_messages(:inbox_read)
    message.update!(folder: "Receipts")
    server = FakeImapServer.new(folders: %w[INBOX Receipts])

    connect_to_imap(server) do
      assert_enqueued_with(job: RemoveFolderMailJob, args: [ @account.id, "Receipts", nil ]) { @service.delete_folder("Receipts") }
    end

    assert_equal %w[Receipts], server.deleted
    assert_empty @account.reload.custom_folders
    assert ::Mails::Message.exists?(message.id)
  end
end
