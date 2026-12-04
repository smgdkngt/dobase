# frozen_string_literal: true

require "test_helper"

module Tools
  module Files
    module Items
      class SharesControllerTest < ActionDispatch::IntegrationTest
        setup do
          sign_in_as users(:one)
          @tool = tools(:my_files)
          @file_with_share = file_items(:readme)
          @file_without_share = file_items(:report)
        end

        test "show for file with share returns share info in turbo frame" do
          get tool_files_item_share_path(@tool, @file_with_share)
          assert_response :success
          assert_select "turbo-frame#share-content-file-#{@file_with_share.id}"
          assert_select "input[type='date'][name='expires_at'][min='#{Date.current}']"
          assert_includes response.body, "Remove Share"
        end

        test "show for file without share returns create form in turbo frame" do
          get tool_files_item_share_path(@tool, @file_without_share)
          assert_response :success
          assert_select "turbo-frame#share-content-file-#{@file_without_share.id}"
          assert_includes response.body, "Create Link"
        end

        test "create generates a share link" do
          assert_difference "::Files::Share.count", 1 do
            post tool_files_item_share_path(@tool, @file_without_share), params: { expires_at: 1.week.from_now.to_date }
          end
          assert_response :success
          assert_includes response.body, "turbo-frame"
          assert_includes response.body, "Remove Share"
        end

        test "the share dialog and the file's sharing panel show the expiry as a short date" do
          file_shares(:readme_share).update!(expires_at: Time.zone.local(2030, 9, 16, 12))

          get tool_files_item_share_path(@tool, @file_with_share)
          assert_includes response.body, "Expires Sep 16, 2030"

          get tool_files_item_path(@tool, @file_with_share)
          assert_response :success
          assert_includes response.body, "Expires Sep 16, 2030"
          assert_not_includes response.body, "September"
        end

        test "create with password sets password" do
          post tool_files_item_share_path(@tool, @file_without_share), params: { password: "secret123" }
          assert_response :success
          share = @file_without_share.reload.share
          assert share.password_protected?
        end

        test "destroy removes share and redirects" do
          assert_difference "::Files::Share.count", -1 do
            delete tool_files_item_share_path(@tool, @file_with_share)
          end
          assert_redirected_to tool_files_item_path(@tool, @file_with_share)
        end

        test "create via turbo stream selects the link and updates the file page controls" do
          post tool_files_item_share_path(@tool, @file_without_share),
            params: { expires_at: 1.week.from_now.to_date },
            as: :turbo_stream

          assert_response :success
          assert_select "turbo-stream[action='replace'][target='share-content-file-#{@file_without_share.id}']"
          assert_includes response.body, 'data-clipboard-select-on-connect-value="true"'
          assert_includes response.body, "file_#{@file_without_share.id}_share_button"
          assert_includes response.body, "file_#{@file_without_share.id}_sharing_panel"
        end

        test "update changes expiration and password and can remove both" do
          patch tool_files_item_share_path(@tool, @file_with_share),
            params: { expires_at: "2031-04-01", password: "secret" }

          assert_response :success
          share = @file_with_share.reload.share
          assert_equal Date.new(2031, 4, 1), share.expires_at.to_date
          assert share.authenticate("secret")

          patch tool_files_item_share_path(@tool, @file_with_share),
            params: { expires_at: "", password: "", remove_password: "1" }

          assert_response :success
          share.reload
          assert_nil share.expires_at
          assert_not share.password_protected?
        end

        test "update with an unreadable expires_at returns unprocessable entity and preserves expiry" do
          @file_with_share.share.update!(expires_at: "2031-04-01")

          patch tool_files_item_share_path(@tool, @file_with_share),
            params: { expires_at: "not-a-date" },
            as: :turbo_stream

          assert_response :unprocessable_entity
          assert_select "turbo-stream[action='replace'][target='share-content-file-#{@file_with_share.id}']"
          assert_includes response.body, "Expires at is invalid"
          assert_equal Date.new(2031, 4, 1), @file_with_share.reload.share.expires_at.to_date
        end

        test "update returns not found when item has no share" do
          patch tool_files_item_share_path(@tool, @file_without_share),
            params: { expires_at: "2031-04-01" },
            headers: { "Turbo-Frame" => "share-content-file-#{@file_without_share.id}" }
          assert_response :not_found
        end
      end
    end
  end
end
