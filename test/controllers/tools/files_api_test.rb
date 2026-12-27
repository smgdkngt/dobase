# frozen_string_literal: true

require "test_helper"
require "zip"

module Tools
  class FilesApiTest < ActionDispatch::IntegrationTest
    include ActiveJob::TestHelper

    setup do
      @user = users(:one)
      @headers = api_headers(@user)
      @tool = tools(:my_files)
      @documents = file_folders(:documents)
      @readme = file_items(:readme)
      @report = file_items(:report)
    end

    test "listing the top level returns its folders and files" do
      get tool_files_path(@tool), headers: @headers

      assert_response :success
      body = response.parsed_body
      assert_equal @tool.id, body.dig("tool", "id")
      assert_equal tool_files_url(@tool), body["url"]
      assert_nil body["folder"]
      assert_equal [], body["breadcrumbs"]
      assert_equal [ "Documents", "Photos" ], body["folders"].map { |folder| folder["name"] }
      assert_equal [ "readme.txt" ], body["files"].map { |file| file["name"] }

      readme = body["files"].first
      assert readme["shared"]
      assert_nil readme["folder_id"]
      assert_equal tool_files_item_url(@tool, @readme), readme["url"]
      assert_equal tool_files_item_download_url(@tool, @readme), readme["download_url"]
      assert_not body["folders"].first["shared"]
    end

    test "listing a folder returns the folder, its breadcrumbs, subfolders and files" do
      subfolder = file_folders(:nested_folder)
      subfolder.children.create!(tool: @tool, name: "Deeper")

      get tool_files_path(@tool, folder_id: subfolder.id), headers: @headers

      assert_response :success
      body = response.parsed_body
      assert_equal({ "id" => subfolder.id, "name" => "Subfolder", "parent_id" => @documents.id }, body["folder"])
      assert_equal [ { "id" => @documents.id, "name" => "Documents", "parent_id" => nil } ], body["breadcrumbs"]
      assert_equal [ "Deeper" ], body["folders"].map { |folder| folder["name"] }
      assert_equal [], body["files"]

      get tool_files_path(@tool, folder_id: @documents.id), headers: @headers

      assert_equal [ "Subfolder" ], response.parsed_body["folders"].map { |folder| folder["name"] }
      assert_equal [ "report.pdf" ], response.parsed_body["files"].map { |file| file["name"] }
    end

    test "listing doesn't store the view preference cookie" do
      get tool_files_path(@tool, view: "list", sort: "size", dir: "desc"), headers: @headers

      assert_response :success
      assert_nil response.cookies["files_view"]
      assert_nil response.cookies["files_sort"]
      assert_nil response.cookies["files_dir"]
    end

    test "listing supports full-text search with folder_path and excerpt, and sorting" do
      acme = @tool.file_folders.create!(name: "Acme")
      perform_enqueued_jobs do
        @tool.file_items.create!(name: "call.md", folder: acme,
          file: { io: StringIO.new("Client asked about chinchilla delivery dates."), filename: "call.md", content_type: "text/markdown" })
      end

      get tool_files_path(@tool, q: "chinchilla"), headers: @headers
      assert_response :success
      body = response.parsed_body
      assert_equal "chinchilla", body["query"]
      assert_equal 1, body["files"].size
      assert_equal "call.md", body["files"].first["name"]
      assert_equal "Acme", body["files"].first["folder_path"]
      assert_includes body["files"].first["excerpt"], "chinchilla"

      get tool_files_path(@tool, folder_id: @documents.id, q: "chinchilla"), headers: @headers
      assert_response :success
      assert_equal [], response.parsed_body["files"]

      @tool.file_items.create!(name: "small.txt", file_size: 10, created_at: 2.days.ago)
      @tool.file_items.create!(name: "big.txt", file_size: 50_000, created_at: 1.hour.ago)
      get tool_files_path(@tool, sort: "size", dir: "desc"), headers: @headers
      assert_response :success
      assert_equal "size", response.parsed_body["sort"]
      assert_equal "desc", response.parsed_body["dir"]
      assert_equal "big.txt", response.parsed_body["files"].first["name"]
    end

    test "uploading a duplicate adds it by default, and supports on_conflict ask, replace, keep, and skip" do
      @readme.file.attach(io: StringIO.new("original readme body"), filename: "readme.txt", content_type: "text/plain")

      # Default without on_conflict adds the duplicate alongside the existing file
      assert_difference -> { ::Files::Item.count }, 1 do
        post tool_files_uploads_path(@tool), params: { file: uploaded_file("readme.txt", "duplicate copy") }, headers: @headers
      end
      assert_response :created
      duplicate = ::Files::Item.find(response.parsed_body.sole["id"])
      assert_equal "readme.txt", duplicate.name
      assert_not_equal @readme.id, duplicate.id
      duplicate.destroy!

      # on_conflict=ask returns 409 without saving anything
      assert_no_difference -> { ::Files::Item.count } do
        post tool_files_uploads_path(@tool), params: { file: uploaded_file("readme.txt", "new version"), on_conflict: "ask" }, headers: @headers
      end
      assert_response :conflict
      assert_equal [ @readme.id ], response.parsed_body["conflicts"].pluck("id")

      # on_conflict=replace with an invalid sibling refuses everything and leaves existing untouched
      assert_no_difference -> { ::Files::Item.count } do
        post tool_files_uploads_path(@tool),
          params: { files: [ uploaded_file("readme.txt", "ok"), uploaded_file("bad.exe", "nope") ], on_conflict: "replace" },
          headers: @headers
      end
      assert_response :unprocessable_entity
      assert_not @readme.reload.trashed?

      # on_conflict=replace trashes the old item (restorable), creates a new item, and records file.created
      events_before = Event.maximum(:id).to_i
      perform_enqueued_jobs do
        assert_difference -> { ::Files::Item.count }, 1 do
          post tool_files_uploads_path(@tool), params: { file: uploaded_file("readme.txt", "updated aardvark text"), on_conflict: "replace" }, headers: @headers
        end
      end
      assert_response :created
      replacement = ::Files::Item.find(response.parsed_body.sole["id"])
      assert_not_equal @readme.id, replacement.id
      assert_equal "readme.txt", replacement.name
      assert_equal "updated aardvark text", replacement.file.download
      assert_includes @tool.file_items.active.search("aardvark").to_a, replacement
      assert @readme.reload.trashed?
      assert_equal "original readme body", @readme.file.download
      assert_not_includes @tool.file_items.active.search("original").to_a, @readme

      created_events = Event.where(id: (events_before + 1)..).to_a
      assert_equal [ [ "file.created", replacement.id, "readme.txt" ] ],
        created_events.map { |event| [ event.kind, event.record_id, event.data["name"] ] }

      # The trashed old item can still be restored
      @readme.restore!
      assert_not @readme.reload.trashed?
      @readme.trash!

      post tool_files_uploads_path(@tool), params: { file: uploaded_file("readme.txt", "copy"), on_conflict: "keep" }, headers: @headers
      assert_response :created
      assert_equal "readme (2).txt", response.parsed_body.first["name"]

      post tool_files_uploads_path(@tool), params: { files: [ uploaded_file("readme.txt", "ignored"), uploaded_file("fresh.txt", "kept") ], on_conflict: "skip" }, headers: @headers
      assert_response :created
      assert_equal [ "fresh.txt" ], response.parsed_body.pluck("name")

      post tool_files_uploads_path(@tool), params: { file: uploaded_file("readme.txt", "x"), on_conflict: "bogus" }, headers: @headers
      assert_response :unprocessable_entity
    end

    test "show returns the file with its share and never the password" do
      @readme.share.update!(password: "moonshot")

      get tool_files_item_path(@tool, @readme), headers: @headers

      assert_response :success
      body = response.parsed_body
      assert_equal "readme.txt", body["name"]
      assert_equal "text/plain", body["content_type"]
      assert_equal share_url(@readme.share.token), body.dig("share", "url")
      assert body.dig("share", "password_protected")
      assert_equal 3, body.dig("share", "download_count")
      assert_not_includes response.body, "moonshot"
      assert_not_includes response.body, @readme.share.reload.password_digest
    end

    test "show returns a null share for a file that isn't shared" do
      get tool_files_item_path(@tool, @report), headers: @headers

      assert_response :success
      assert_nil response.parsed_body["share"]
      assert_not response.parsed_body["shared"]
    end

    test "update renames a file" do
      patch tool_files_item_path(@tool, @readme), params: { name: "README.md" }, headers: @headers, as: :json

      assert_response :success
      assert_equal "README.md", response.parsed_body["name"]
      assert_equal "README.md", @readme.reload.name
      assert_equal @user, @readme.updated_by
    end

    # Downloads and share links serve a file under its name, so a rename is
    # held to the same list as an upload.
    test "update refuses to rename a file to a program" do
      [ "setup.exe", "Setup.EXE", "install.sh", "setup.exe.", "setup.exe " ].each do |name|
        patch tool_files_item_path(@tool, @readme), params: { name: name }, headers: @headers, as: :json

        assert_response :unprocessable_entity, "for #{name.inspect}"
        assert_equal [ "File type .#{name[/exe|sh/i].downcase} is not allowed for security reasons" ], response.parsed_body["errors"]
        assert_equal "readme.txt", @readme.reload.name
      end
    end

    test "a program without an extension is refused, and one that is here already can still be thrown away" do
      program = "\x7FELF\x02\x01\x01".b + "\0" * 9 + "\x02\0"
      upload = Rack::Test::UploadedFile.new(StringIO.new(program), "application/octet-stream", original_filename: "tool")
      assert_no_difference("::Files::Item.count") { post tool_files_uploads_path(@tool), params: { files: [ upload ] }, headers: @headers }
      assert_response :unprocessable_entity

      @readme.file.attach(io: StringIO.new("text"), filename: "tool")
      @readme.file.blob.update_column(:content_type, "application/x-elf")
      item = ::Files::Item.find(@readme.id)
      assert item.update(trashed_at: Time.current), item.errors.full_messages.to_sentence
    end

    test "a file that already has a blocked name can still be moved" do
      @readme.update_column(:name, "legacy.exe")

      patch tool_files_item_path(@tool, @readme), params: { folder_id: @documents.id }, headers: @headers, as: :json

      assert_response :success
      assert_equal @documents, @readme.reload.folder
    end

    test "update accepts attributes nested under file, as the web sends them" do
      patch tool_files_item_path(@tool, @readme), params: { file: { name: "notes.txt" } }, headers: @headers, as: :json

      assert_response :success
      assert_equal "notes.txt", @readme.reload.name
    end

    test "update with a blank name returns errors" do
      patch tool_files_item_path(@tool, @readme), params: { name: "" }, headers: @headers, as: :json

      assert_response :unprocessable_entity
      assert_includes response.parsed_body["errors"], "Name can't be blank"
    end

    test "update moves a file into a folder and back to the top level" do
      patch tool_files_item_path(@tool, @readme), params: { folder_id: @documents.id }, headers: @headers, as: :json

      assert_response :success
      assert_equal @documents.id, response.parsed_body["folder_id"]
      assert_equal @documents, @readme.reload.folder

      patch tool_files_item_path(@tool, @readme), params: { folder_id: nil }, headers: @headers, as: :json

      assert_response :success
      assert_nil response.parsed_body["folder_id"]
      assert_nil @readme.reload.folder_id
    end

    test "update refuses to move a file into a folder of another tool" do
      other_folder = other_files_tool.file_folders.create!(name: "Elsewhere")

      patch tool_files_item_path(@tool, @readme), params: { folder_id: other_folder.id }, headers: @headers, as: :json

      assert_response :not_found
      assert_nil @readme.reload.folder_id
    end

    test "destroy moves a file to trash" do
      delete tool_files_item_path(@tool, @readme), headers: @headers, as: :json

      assert_response :no_content
      assert @readme.reload.trashed?
      assert_not ::Files::Item.active.exists?(@readme.id)
    end

    test "uploading a single file returns it" do
      post tool_files_uploads_path(@tool), params: { file: uploaded_file("notes.txt", "hello"), folder_id: @documents.id }, headers: @headers

      assert_response :created
      files = response.parsed_body
      assert_equal 1, files.size
      assert_equal "notes.txt", files.first["name"]
      assert_equal 5, files.first["file_size"]
      assert_equal @documents.id, files.first["folder_id"]
      assert_equal @user.id, files.first.dig("creator", "id")
      assert_equal "hello", ::Files::Item.find(files.first["id"]).file.download
    end

    test "uploading several files returns them all and notifies collaborators once" do
      user_two = users(:two)
      @tool.collaborators.create!(user: user_two, role: "collaborator")

      assert_difference -> { user_two.notifications.count }, 1 do
        post tool_files_uploads_path(@tool), params: { files: [ uploaded_file("one.txt", "1"), uploaded_file("two.txt", "22") ] }, headers: @headers
      end

      assert_response :created
      assert_equal [ "one.txt", "two.txt" ], response.parsed_body.map { |file| file["name"] }
      assert_equal [ nil, nil ], response.parsed_body.map { |file| file["folder_id"] }
    end

    test "uploading saves nothing when one of the files is refused" do
      assert_no_difference -> { ::Files::Item.count } do
        post tool_files_uploads_path(@tool), params: { files: [ uploaded_file("notes.txt", "fine"), uploaded_file("install.sh", "rm -rf") ] }, headers: @headers
      end

      assert_response :unprocessable_entity
      assert_equal [ "install.sh: File type .sh is not allowed for security reasons" ], response.parsed_body["errors"]
    end

    test "uploading without a file returns errors" do
      post tool_files_uploads_path(@tool), params: { folder_id: @documents.id }, headers: @headers

      assert_response :unprocessable_entity
      assert_equal [ "No file was uploaded" ], response.parsed_body["errors"]
    end

    test "download sends the file's bytes" do
      @readme.file.attach(io: StringIO.new("hello world"), filename: "readme.txt", content_type: "text/plain")

      get tool_files_item_download_path(@tool, @readme), headers: @headers

      assert_response :success
      assert_equal "hello world", response.body
      assert_match 'attachment; filename="readme.txt"', response.headers["Content-Disposition"]
    end

    test "folder download sends a zip of everything inside" do
      @report.file.attach(io: StringIO.new("quarterly numbers"), filename: "report.pdf", content_type: "application/pdf")
      nested_file = @tool.file_items.new(name: "notes.txt", folder: file_folders(:nested_folder))
      nested_file.file.attach(io: StringIO.new("nested notes"), filename: "notes.txt", content_type: "text/plain")
      nested_file.save!

      get tool_files_folder_download_path(@tool, @documents), headers: @headers

      assert_response :success
      assert_equal "application/zip", response.media_type
      entries = {}
      Zip::InputStream.open(StringIO.new(response.body)) do |zip|
        while (entry = zip.get_next_entry)
          entries[entry.name] = zip.read
        end
      end
      assert_equal({ "report.pdf" => "quarterly numbers", "Subfolder/notes.txt" => "nested notes" }, entries)
    end

    test "folder download of a folder too large to zip answers 413 with the reason" do
      @report.file.attach(io: StringIO.new("quarterly numbers"), filename: "report.pdf", content_type: "application/pdf")

      stub_const(::Files::FolderArchive, :MAX_FILES, 0) do
        get tool_files_folder_download_path(@tool, @documents), headers: @headers
      end

      assert_response :content_too_large
      assert_equal "Documents is too large to download as a zip. Zips are limited to 1 GB and 0 files.", response.parsed_body["error"]
    end

    test "folders can be created, renamed and deleted with their contents" do
      subfolder = file_folders(:nested_folder)

      post tool_files_folders_path(@tool), params: { name: "Contracts", parent_id: @documents.id }, headers: @headers, as: :json

      assert_response :created
      folder_id = response.parsed_body["id"]
      assert_equal "Contracts", response.parsed_body["name"]
      assert_equal @documents.id, response.parsed_body["parent_id"]
      assert_equal tool_files_url(@tool, folder_id: folder_id), response.parsed_body["url"]

      patch tool_files_folder_path(@tool, folder_id), params: { name: "Legal" }, headers: @headers, as: :json

      assert_response :success
      assert_equal "Legal", response.parsed_body["name"]

      delete tool_files_folder_path(@tool, @documents), headers: @headers, as: :json

      assert_response :no_content
      assert ::Files::Folder.find(folder_id).trashed?
      assert subfolder.reload.trashed?
      assert @report.reload.trashed?
    end

    test "trash lists trashed folders and files and restoration restores them" do
      @readme.trash!
      @documents.trash!

      get tool_files_trash_path(@tool), headers: @headers
      assert_response :success
      assert_equal [ @documents.id ], response.parsed_body["folders"].pluck("id")
      assert_equal [ @readme.id ], response.parsed_body["files"].pluck("id")

      post tool_files_item_restoration_path(@tool, @readme), headers: @headers, as: :json
      assert_response :success
      assert_not @readme.reload.trashed?

      post tool_files_folder_restoration_path(@tool, @documents), headers: @headers, as: :json
      assert_response :success
      assert_not @documents.reload.trashed?
      assert_not @report.reload.trashed?
    end

    test "tokens cannot permanently delete or empty files trash" do
      @readme.trash!
      @documents.trash!

      delete tool_files_item_purge_path(@tool, @readme), headers: @headers, as: :json
      assert_response :forbidden
      assert ::Files::Item.exists?(@readme.id)

      delete tool_files_folder_purge_path(@tool, @documents), headers: @headers, as: :json
      assert_response :forbidden
      assert ::Files::Folder.exists?(@documents.id)

      delete tool_files_trash_path(@tool), headers: @headers, as: :json
      assert_response :forbidden
      assert ::Files::Item.exists?(@readme.id)
    end

    test "creating a folder in a folder of another tool is not found" do
      other_folder = other_files_tool.file_folders.create!(name: "Elsewhere")

      assert_no_difference -> { ::Files::Folder.count } do
        post tool_files_folders_path(@tool), params: { name: "Sneaky", parent_id: other_folder.id }, headers: @headers, as: :json
      end

      assert_response :not_found
    end

    test "creating a folder past the maximum depth returns errors" do
      parent = @tool.file_folders.create!(name: "Deep")
      parent.update_column(:depth, ::Files::Folder::MAX_DEPTH - 1)

      post tool_files_folders_path(@tool), params: { name: "Too deep", parent_id: parent.id }, headers: @headers, as: :json

      assert_response :unprocessable_entity
      assert_includes response.parsed_body["errors"], "Maximum folder depth of 10 reached"
    end

    test "update moves a folder into another folder and back to the top level" do
      photos = file_folders(:photos)

      patch tool_files_folder_path(@tool, photos), params: { parent_id: @documents.id }, headers: @headers, as: :json

      assert_response :success
      assert_equal @documents.id, response.parsed_body["parent_id"]
      assert_equal 1, photos.reload.depth

      patch tool_files_folder_path(@tool, photos), params: { parent_id: nil }, headers: @headers, as: :json

      assert_response :success
      assert_nil photos.reload.parent_id
      assert_equal 0, photos.depth
    end

    test "a folder can't be moved into itself or one of its subfolders" do
      [ @documents, file_folders(:nested_folder) ].each do |target|
        patch tool_files_folder_path(@tool, @documents), params: { parent_id: target.id }, headers: @headers, as: :json

        assert_response :unprocessable_entity
        assert_equal [ "A folder can't be moved into itself or one of its subfolders" ], response.parsed_body["errors"]
        assert_nil @documents.reload.parent_id
      end
    end

    test "a folder can't be moved into a folder of another tool" do
      other_folder = other_files_tool.file_folders.create!(name: "Elsewhere")

      patch tool_files_folder_path(@tool, @documents), params: { parent_id: other_folder.id }, headers: @headers, as: :json

      assert_response :not_found
      assert_nil @documents.reload.parent_id
    end

    test "a file's share link can be shown without exposing the password" do
      share = @report.create_share!(created_by: @user, expires_at: Time.zone.parse("2030-01-15"), password: "moonshot")

      get tool_files_item_share_path(@tool, @report), headers: @headers

      assert_response :success
      body = response.parsed_body
      assert_equal share_url(share.token), body["url"]
      assert_equal Time.zone.parse("2030-01-15"), Time.zone.parse(body["expires_at"])
      assert body["password_protected"]
      assert_equal 0, body["download_count"]
      assert_equal %w[url expires_at password_protected download_count created_at].sort, body.keys.sort
      assert_not_includes response.body, "moonshot"
      assert_not_includes response.body, share.password_digest
    end

    test "a file or folder without a share link has none to show" do
      get tool_files_item_share_path(@tool, @report), headers: @headers
      assert_response :not_found

      get tool_files_folder_share_path(@tool, @documents), headers: @headers
      assert_response :not_found
    end

    test "tokens can't create or remove public share links" do
      post tool_files_item_share_path(@tool, @report), params: { password: "moonshot" }, headers: @headers, as: :json
      assert_response :forbidden
      assert_nil @report.reload.share

      post tool_files_folder_share_path(@tool, @documents), headers: @headers, as: :json
      assert_response :forbidden
      assert_nil @documents.reload.share

      delete tool_files_item_share_path(@tool, @readme), headers: @headers, as: :json
      assert_response :forbidden
      assert_not_nil @readme.reload.share

      patch tool_files_item_share_path(@tool, @readme), params: { password: "changed" }, headers: @headers, as: :json
      assert_response :forbidden
      assert_not @readme.reload.share.password_protected?

      folder_share = @documents.create_share!(created_by: @user)
      patch tool_files_folder_share_path(@tool, @documents), params: { password: "changed" }, headers: @headers, as: :json
      assert_response :forbidden
      assert_not folder_share.reload.password_protected?
    end

    test "read-only tokens can list and download but not change anything" do
      headers = api_headers(@user, permission: "read")
      @readme.file.attach(io: StringIO.new("hello world"), filename: "readme.txt", content_type: "text/plain")

      get tool_files_path(@tool), headers: headers
      assert_response :success

      get tool_files_item_download_path(@tool, @readme), headers: headers
      assert_response :success

      patch tool_files_item_path(@tool, @readme), params: { name: "Nope" }, headers: headers, as: :json
      assert_response :forbidden

      post tool_files_uploads_path(@tool), params: { file: uploaded_file("notes.txt", "hello") }, headers: headers
      assert_response :forbidden

      post tool_files_folders_path(@tool), params: { name: "Nope" }, headers: headers, as: :json
      assert_response :forbidden

      post tool_files_item_share_path(@tool, @report), headers: headers, as: :json
      assert_response :forbidden

      delete tool_files_folder_path(@tool, @documents), headers: headers, as: :json
      assert_response :forbidden

      assert_equal "readme.txt", @readme.reload.name
      assert_nil @report.reload.share
      assert ::Files::Folder.exists?(@documents.id)
    end

    test "files and folders are only reachable through their own tool" do
      other_tool = other_files_tool

      get tool_files_path(other_tool, folder_id: @documents.id), headers: @headers
      assert_response :not_found

      get tool_files_item_path(other_tool, @readme), headers: @headers
      assert_response :not_found

      get tool_files_item_download_path(other_tool, @readme), headers: @headers
      assert_response :not_found

      get tool_files_folder_download_path(other_tool, @documents), headers: @headers
      assert_response :not_found

      patch tool_files_folder_path(other_tool, @documents), params: { name: "Nope" }, headers: @headers, as: :json
      assert_response :not_found

      get tool_files_item_share_path(other_tool, @readme), headers: @headers
      assert_response :not_found

      post tool_files_uploads_path(other_tool), params: { file: uploaded_file("notes.txt", "hello"), folder_id: @documents.id }, headers: @headers
      assert_response :not_found

      assert_equal "Documents", @documents.reload.name
    end

    test "tools the user can't access are forbidden" do
      headers = api_headers(users(:two))

      get tool_files_path(@tool), headers: headers
      assert_response :forbidden

      get tool_files_item_path(@tool, @readme), headers: headers
      assert_response :forbidden

      get tool_files_item_download_path(@tool, @readme), headers: headers
      assert_response :forbidden

      get tool_files_item_share_path(@tool, @readme), headers: headers
      assert_response :forbidden
    end

    private

    def other_files_tool
      Tool.create!(name: "Other Files", tool_type: tool_types(:files), owner: @user)
    end

    def uploaded_file(name, content)
      Rack::Test::UploadedFile.new(StringIO.new(content), "text/plain", original_filename: name)
    end
  end
end
