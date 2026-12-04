# frozen_string_literal: true

require "test_helper"

module Tools
  module Files
    module Folders
      class SharesControllerTest < ActionDispatch::IntegrationTest
        setup do
          sign_in_as users(:one)
          @tool = tools(:my_files)
          @folder = file_folders(:documents)
        end

        test "show uses a folder-scoped turbo frame and sets min today on edit form" do
          @folder.create_share!(created_by: users(:one), expires_at: "2030-01-01")

          get tool_files_folder_share_path(@tool, @folder)

          assert_response :success
          assert_select "turbo-frame#share-content-folder-#{@folder.id}"
          assert_select "input[type='date'][name='expires_at'][min='#{Date.current}']"
        end

        test "create generates a share link and marks it to select on connect" do
          assert_difference "::Files::Share.count", 1 do
            post tool_files_folder_share_path(@tool, @folder),
              params: { expires_at: 1.week.from_now.to_date },
              as: :turbo_stream
          end

          assert_response :success
          assert_select "turbo-stream[action='replace'][target='share-content-folder-#{@folder.id}']"
          assert_includes response.body, 'data-clipboard-select-on-connect-value="true"'
          assert_includes response.body, "Remove Share"
        end

        test "update changes expiration and password on a folder share" do
          share = @folder.create_share!(created_by: users(:one), expires_at: "2030-01-01")

          patch tool_files_folder_share_path(@tool, @folder),
            params: { expires_at: "2031-06-15", password: "folder-pass" },
            as: :turbo_stream

          assert_response :success
          assert_select "turbo-stream[action='replace'][target='share-content-folder-#{@folder.id}']"
          assert_equal Date.new(2031, 6, 15), share.reload.expires_at.to_date
          assert share.authenticate("folder-pass")

          patch tool_files_folder_share_path(@tool, @folder),
            params: { expires_at: "", remove_password: "1" }

          assert_response :success
          assert_nil share.reload.expires_at
          assert_not share.password_protected?
        end

        test "update with an unreadable expires_at returns unprocessable entity and preserves expiry" do
          share = @folder.create_share!(created_by: users(:one), expires_at: "2030-01-01")

          patch tool_files_folder_share_path(@tool, @folder),
            params: { expires_at: "2030-02-31" },
            as: :turbo_stream

          assert_response :unprocessable_entity
          assert_select "turbo-stream[action='replace'][target='share-content-folder-#{@folder.id}']"
          assert_includes response.body, "Expires at is invalid"
          assert_equal Date.new(2030, 1, 1), share.reload.expires_at.to_date
        end

        test "update returns not found when folder has no share" do
          patch tool_files_folder_share_path(@tool, @folder),
            params: { expires_at: "2031-06-15" },
            headers: { "Turbo-Frame" => "share-content-folder-#{@folder.id}" }
          assert_response :not_found
        end
      end
    end
  end
end
