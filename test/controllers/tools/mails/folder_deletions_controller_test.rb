# frozen_string_literal: true

require "test_helper"

module Tools
  module Mails
    class FolderDeletionsControllerTest < ActionDispatch::IntegrationTest
      setup do
        sign_in_as users(:one)
        @tool = tools(:my_mail)
        @account = mails_accounts(:primary)
        @account.update!(synced_folders: %w[INBOX Sent Receipts].to_json)
        @server = FakeImapServer.new(folders: %w[INBOX Sent Receipts])
      end

      test "a folder of the account's own is deleted on the server, with its mail" do
        receipt = mails_messages(:inbox_read)
        receipt.update!(folder: "Receipts")

        connect_to_imap(@server) do
          assert_enqueued_with(job: RemoveFolderMailJob, args: [ @account.id, "Receipts", users(:one).id ]) do
            delete tool_folder_deletion_path(@tool, folder: "Receipts")
          end
        end

        assert_redirected_to tool_mails_path(@tool)
        assert_equal %w[Receipts], @server.deleted
        assert_empty @account.reload.custom_folders

        perform_enqueued_jobs(only: RemoveFolderMailJob)
        assert_not ::Mails::Message.exists?(receipt.id)
      end

      test "the mail page's own folders aren't deleted" do
        connect_to_imap(@server) do
          %w[INBOX Sent Drafts Trash Junk].each { |folder| delete tool_folder_deletion_path(@tool, folder: folder) }
        end

        assert_equal "System folders cannot be deleted.", flash[:alert]
        assert_empty @server.deleted
      end

      test "a folder the account doesn't have isn't deleted" do
        connect_to_imap(@server) { delete tool_folder_deletion_path(@tool, folder: "Elsewhere") }

        assert_equal "Folder not found.", flash[:alert]
        assert_empty @server.deleted
      end

      test "the folder's right-click menu asks before deleting" do
        get tool_mails_path(@tool)

        assert_select ".mail-folder-rail [data-context-menu][data-mail-folder='Receipts'] template" do |template|
          assert_includes template.to_html, %(data-turbo-method="delete")
          assert_includes template.to_html, "data-turbo-confirm"
          assert_includes template.to_html, "mail-folders#openRename"
        end
        assert_select "[data-context-menu][data-mail-folder='INBOX']", count: 0
        assert_select "[data-context-menu][data-mail-folder='Sent']", count: 0
      end

      test "someone without the tool can't delete its folders" do
        sign_in_as users(:two)

        connect_to_imap(@server) { delete tool_folder_deletion_path(@tool, folder: "Receipts") }

        assert_empty @server.deleted
      end

      test "an access token can't delete a folder" do
        connect_to_imap(@server) { delete tool_folder_deletion_path(@tool, folder: "Receipts"), headers: api_headers(users(:one)) }

        assert_response :forbidden
        assert_empty @server.deleted
      end
    end
  end
end
