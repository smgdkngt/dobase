# frozen_string_literal: true

require "test_helper"

module Profiles
  class RecoveryCodesControllerTest < ActionDispatch::IntegrationTest
    setup do
      @user = users(:with_otp)
      @initial_codes = @user.generate_recovery_codes
      sign_in_as @user
    end

    test "create with correct password regenerates codes and locks the modal" do
      post profile_recovery_codes_path, params: { password: "password" }, headers: { "Turbo-Frame" => "profile-form" }

      assert_response :success
      assert_select "[data-modal-locked]"
      assert_select "button", text: "Download .txt"
      assert_select "button", text: "Copy all codes"
      assert_select "a", text: "Done"
      assert_includes response.body, "New recovery codes"

      @user.reload
      assert_equal User::RECOVERY_CODE_COUNT, @user.recovery_codes_remaining
      assert_not @user.verify_recovery_code(@initial_codes.first)
    end

    test "create with wrong password keeps existing codes and renders error inline" do
      post profile_recovery_codes_path, params: { password: "wrong" }, headers: { "Turbo-Frame" => "profile-form" }

      assert_response :unprocessable_entity
      assert_includes response.body, "Incorrect password"
      assert_select "[data-tabs-open-value='security']"
      assert @user.reload.verify_recovery_code(@initial_codes.first)
    end

    test "create redirects when 2FA is not enabled" do
      sign_in_as users(:one)

      post profile_recovery_codes_path, params: { password: "password" }

      assert_redirected_to edit_profile_path(tab: "security")
    end

    test "create is forbidden for access tokens" do
      post profile_recovery_codes_path, params: { password: "password" }, headers: api_headers(@user)

      assert_response :forbidden
      assert @user.reload.verify_recovery_code(@initial_codes.first)
    end
  end
end
