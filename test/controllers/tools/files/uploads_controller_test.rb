# frozen_string_literal: true

require "test_helper"

module Tools
  module Files
    class UploadsControllerTest < ActionDispatch::IntegrationTest
      setup do
        sign_in_as users(:one)
        @tool = tools(:my_files)
        @folder = file_folders(:documents)
      end

      test "the upload form saves the files and redirects to their folder" do
        assert_difference "@folder.files.count", 2 do
          post tool_files_uploads_path(@tool), params: { folder_id: @folder.id, files: [ uploaded_file("one.txt"), uploaded_file("two.txt") ] }
        end
        assert_redirected_to tool_files_path(@tool, folder_id: @folder.id)
      end

      test "a refused upload saves nothing and redirects with an alert" do
        assert_no_difference "::Files::Item.count" do
          post tool_files_uploads_path(@tool), params: { folder_id: @folder.id, files: [ uploaded_file("one.txt"), uploaded_file("setup.exe") ] }
        end
        assert_redirected_to tool_files_path(@tool, folder_id: @folder.id)
        assert_equal "setup.exe: File type .exe is not allowed for security reasons", flash[:alert]
      end

      test "a dropped upload answers JSON" do
        post tool_files_uploads_path(@tool), params: { files: [ uploaded_file("one.txt") ] }, headers: { "Accept" => "application/json" }
        assert_response :created

        post tool_files_uploads_path(@tool), params: { files: [ uploaded_file("setup.exe") ] }, headers: { "Accept" => "application/json" }
        assert_response :unprocessable_entity
        assert_equal [ "setup.exe: File type .exe is not allowed for security reasons" ], response.parsed_body["errors"]
      end

      test "uploading a duplicate adds it by default, returns 409 with on_conflict=ask, and handles replace, keep, skip" do
        existing = file_items(:report)
        existing.file.attach(io: StringIO.new("original report"), filename: existing.name, content_type: "application/pdf")

        assert_difference "@folder.files.active.count", 1 do
          post tool_files_uploads_path(@tool), params: { folder_id: @folder.id, files: [ uploaded_file(existing.name) ] }, headers: { "Accept" => "application/json" }
        end
        assert_response :created
        duplicate = ::Files::Item.find(response.parsed_body.sole["id"])
        assert_equal existing.name, duplicate.name
        duplicate.destroy!

        assert_no_difference "::Files::Item.count" do
          post tool_files_uploads_path(@tool), params: { folder_id: @folder.id, on_conflict: "ask", files: [ uploaded_file(existing.name) ] }, headers: { "Accept" => "application/json" }
        end
        assert_response :conflict
        assert_equal [ existing.name ], response.parsed_body["conflicts"].pluck("name")

        assert_no_difference "@folder.files.active.count" do
          assert_difference "::Files::Item.count", 1 do
            post tool_files_uploads_path(@tool), params: { folder_id: @folder.id, on_conflict: "replace", files: [ uploaded_file(existing.name) ] }, headers: { "Accept" => "application/json" }
          end
        end
        assert_response :created
        replaced_with = ::Files::Item.find(response.parsed_body.sole["id"])
        assert_not_equal existing.id, replaced_with.id
        assert existing.reload.trashed?
        assert_equal "original report", existing.file.download

        assert_difference "@folder.files.active.count", 1 do
          post tool_files_uploads_path(@tool), params: { folder_id: @folder.id, on_conflict: "keep", files: [ uploaded_file(existing.name) ] }, headers: { "Accept" => "application/json" }
        end
        assert_response :created
        assert_equal [ "report (2).pdf" ], response.parsed_body.pluck("name")

        assert_no_difference "@folder.files.active.count" do
          post tool_files_uploads_path(@tool), params: { folder_id: @folder.id, on_conflict: "skip", files: [ uploaded_file(existing.name) ] }, headers: { "Accept" => "application/json" }
        end
        assert_response :ok
        assert_equal [], response.parsed_body
      end

      private

      def uploaded_file(name)
        Rack::Test::UploadedFile.new(StringIO.new("content of #{name}"), "application/octet-stream", original_filename: name)
      end
    end
  end
end
