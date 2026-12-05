# frozen_string_literal: true

require "test_helper"

module Tools
  module Mails
    class FolderRenamesControllerTest < ActionDispatch::IntegrationTest
      setup do
        sign_in_as users(:one)
        @tool = tools(:my_mail)
        @account = mails_accounts(:primary)
        @account.update!(synced_folders: %w[INBOX Sent Receipts].to_json)
        @server = FakeImapServer.new(folders: %w[INBOX Sent Receipts])
      end

      test "a folder of the account's own is renamed on the server, and the page goes to it" do
        connect_to_imap(@server) { post tool_folder_rename_path(@tool), params: { folder: "Receipts", new_name: "Invoices" } }

        assert_redirected_to tool_mails_path(@tool, folder: "Invoices")
        assert_equal [ %w[Receipts Invoices] ], @server.renamed
        assert_equal %w[Invoices], @account.reload.custom_folders
      end

      test "the mail page's own folders aren't renamed" do
        connect_to_imap(@server) do
          %w[INBOX Sent Drafts Trash Junk].each do |folder|
            post tool_folder_rename_path(@tool), params: { folder: folder, new_name: "Other" }
            assert_redirected_to tool_mails_path(@tool)
          end
        end

        assert_equal "System folders cannot be renamed.", flash[:alert]
        assert_empty @server.renamed
      end

      test "a folder can't take the name of one of the mail page's own, or a name the server can't have" do
        connect_to_imap(@server) do
          [ "Sent", "", "Bad*Name" ].each do |name|
            post tool_folder_rename_path(@tool), params: { folder: "Receipts", new_name: name }
            assert_redirected_to tool_mails_path(@tool, folder: "Receipts")
          end
        end

        assert_empty @server.renamed
      end

      test "a folder the account doesn't have isn't renamed" do
        connect_to_imap(@server) { post tool_folder_rename_path(@tool), params: { folder: "Elsewhere", new_name: "Other" } }

        assert_equal "Folder not found.", flash[:alert]
        assert_empty @server.renamed
      end

      test "someone without the tool can't rename its folders" do
        sign_in_as users(:two)

        connect_to_imap(@server) { post tool_folder_rename_path(@tool), params: { folder: "Receipts", new_name: "Invoices" } }

        assert_empty @server.renamed
      end

      test "an access token can't rename a folder" do
        connect_to_imap(@server) do
          post tool_folder_rename_path(@tool), params: { folder: "Receipts", new_name: "Invoices" }, headers: api_headers(users(:one)), as: :json
        end

        assert_response :forbidden
        assert_empty @server.renamed
      end
    end
  end
end
