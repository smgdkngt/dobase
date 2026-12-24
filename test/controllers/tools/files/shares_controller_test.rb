# frozen_string_literal: true

require "test_helper"

module Tools
  module Files
    class SharesControllerTest < ActionDispatch::IntegrationTest
      setup do
        @file = file_items(:readme)
        @share = file_shares(:readme_share)
      end

      test "shows a shared file" do
        get share_path(@share.token)

        assert_response :success
        assert_includes response.body, @file.name
      end

      test "a shared spreadsheet is shown as a table, its cells as text" do
        item = tools(:my_files).file_items.create!(name: "list.csv", file: { io: StringIO.new("Name,Note\nAnn,<script>alert(1)</script>\n"), filename: "list.csv", content_type: "text/csv" })
        share = item.create_share!(created_by: users(:one))

        get share_path(share.token)

        assert_response :success
        assert_select "table.cell-table td", "Ann"
        assert_select "table.cell-table td", "<script>alert(1)</script>"
        assert_select "table.cell-table script", 0
      end

      test "an unknown link is not found" do
        get share_path("no-such-token")

        assert_response :not_found
        assert_includes response.body, "Not Found"
      end

      test "an expired link says so and hides the file" do
        @share.update!(expires_at: 1.day.ago)

        get share_path(@share.token)

        assert_response :gone
        assert_includes response.body, "Link Expired"
        assert_not_includes response.body, @file.name
      end

      test "a password-protected link asks for the password and hides the file" do
        @share.update!(password: "correct horse")

        get share_path(@share.token)

        assert_response :unauthorized
        assert_includes response.body, "Password Required"
        assert_not_includes response.body, @file.name
      end

      test "the password form posts the password instead of putting it in the URL" do
        @share.update!(password: "correct horse")

        get share_path(@share.token)

        assert_select "form[action='#{share_unlock_path(@share.token)}'][method='post'] input[type='password'][name='password']"
      end

      test "a wrong password keeps the link locked" do
        @share.update!(password: "correct horse")

        post share_unlock_path(@share.token), params: { password: "battery staple" }

        assert_response :unprocessable_entity
        assert_includes response.body, "Incorrect password"
        assert_not_includes response.body, @file.name

        get share_path(@share.token)
        assert_response :unauthorized
      end

      test "the right password unlocks the link" do
        @share.update!(password: "correct horse")

        post share_unlock_path(@share.token), params: { password: "correct horse" }
        assert_redirected_to share_path(@share.token)

        get share_path(@share.token)
        assert_response :success
        assert_includes response.body, @file.name
      end

      test "a password in the URL doesn't unlock the link" do
        @share.update!(password: "correct horse")

        get share_path(@share.token), params: { password: "correct horse" }

        assert_response :unauthorized
        assert_not_includes response.body, @file.name
      end

      test "unlocking an expired link doesn't open it" do
        @share.update!(password: "correct horse", expires_at: 1.day.ago)

        post share_unlock_path(@share.token), params: { password: "correct horse" }
        get share_path(@share.token)

        assert_response :gone
      end

      test "a link to a trashed file or a file in a deleted tool is not found" do
        @file.trash!

        get share_path(@share.token)
        assert_response :not_found

        @file.restore!
        @file.tool.soft_delete!

        get share_path(@share.token)
        assert_response :not_found
      end

      test "a shared folder links to its subfolders and shows breadcrumbs inside them" do
        documents = file_folders(:documents)
        subfolder = file_folders(:nested_folder)
        deep = tools(:my_files).file_folders.create!(name: "Invoices", parent: subfolder)
        nested_file = tools(:my_files).file_items.create!(name: "january.txt", folder: deep)
        file_items(:report).update!(folder: subfolder)
        folder_share = ::Files::Share.create!(shareable: documents, created_by: users(:one))

        get share_path(folder_share.token)
        assert_response :success
        assert_select "a[href='#{share_path(folder_share.token, folder_id: subfolder.id)}']", text: /Subfolder/
        assert_not_includes response.body, "0 files"
        assert_includes response.body, "1 folder"

        get share_path(folder_share.token, folder_id: deep.id)
        assert_response :success
        assert_select "nav[aria-label='Breadcrumb'] a[href='#{share_path(folder_share.token)}']", text: "Documents"
        assert_select "nav[aria-label='Breadcrumb'] a[href='#{share_path(folder_share.token, folder_id: subfolder.id)}']", text: "Subfolder"
        assert_select "nav[aria-label='Breadcrumb']", text: /Invoices/
        assert_select "a[href='#{share_file_path(folder_share.token, nested_file)}']", text: /january\.txt/
      end

      test "a shared folder lists folders first, then files by name as a person reads it, each with its download" do
        documents = file_folders(:documents)
        documents.files.update_all(trashed_at: Time.current)
        documents.children.update_all(trashed_at: Time.current)
        tool = tools(:my_files)
        names = [ "draaiboek.pdf", "07 slot.txt", "00 intro.txt", "10 nawoord.txt", "03 lied.txt" ]
        files = names.map { |name| tool.file_items.create!(name: name, folder: documents) }
        tool.file_folders.create!(name: "Overig", parent: documents)
        folder_share = ::Files::Share.create!(shareable: documents, created_by: users(:one))

        get share_path(folder_share.token)

        assert_response :success
        assert_equal [ "Overig", "00 intro.txt", "03 lied.txt", "07 slot.txt", "10 nawoord.txt", "draaiboek.pdf" ],
          css_select("ul li .wrap-anywhere").map { |name| name.text.strip }
        files.each do |file|
          assert_select "a[href='#{share_file_download_path(folder_share.token, file)}'][download='#{file.name}']"
        end
      end

      test "a shared subfolder never exposes parent folders above the shared root" do
        subfolder = file_folders(:nested_folder)
        deep = tools(:my_files).file_folders.create!(name: "Invoices", parent: subfolder)
        folder_share = ::Files::Share.create!(shareable: subfolder, created_by: users(:one))

        get share_path(folder_share.token, folder_id: deep.id)
        assert_response :success
        assert_select "nav[aria-label='Breadcrumb'] a[href='#{share_path(folder_share.token)}']", text: "Subfolder"
        assert_not_includes response.body, "Documents"
      end

      test "a shared folder rejects folder_id outside its subtree or trashed" do
        documents = file_folders(:documents)
        subfolder = file_folders(:nested_folder)
        folder_share = ::Files::Share.create!(shareable: documents, created_by: users(:one))

        get share_path(folder_share.token, folder_id: file_folders(:photos).id)
        assert_response :not_found

        subfolder.trash!
        get share_path(folder_share.token, folder_id: subfolder.id)
        assert_response :not_found
      end

      test "unlocking a password-protected folder share preserves folder_id" do
        documents = file_folders(:documents)
        subfolder = file_folders(:nested_folder)
        folder_share = ::Files::Share.create!(shareable: documents, created_by: users(:one), password: "correct horse")

        get share_path(folder_share.token, folder_id: subfolder.id)
        assert_response :unauthorized
        assert_select "input[type='hidden'][name='folder_id'][value='#{subfolder.id}']"

        post share_unlock_path(folder_share.token), params: { password: "correct horse", folder_id: subfolder.id }
        assert_redirected_to share_path(folder_share.token, folder_id: subfolder.id)
      end

      test "changing the share password locks previously unlocked sessions" do
        @share.update!(password: "first secret")

        post share_unlock_path(@share.token), params: { password: "first secret" }
        get share_path(@share.token)
        assert_response :success

        @share.update!(password: "second secret")
        get share_path(@share.token)
        assert_response :unauthorized
      end
    end
  end
end
