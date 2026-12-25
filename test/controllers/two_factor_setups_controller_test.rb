# frozen_string_literal: true

require "test_helper"

class TwoFactorSetupsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @user = users(:one)
    sign_in_as @user
  end

  test "new renders QR code and secret" do
    get new_two_factor_setup_path
    assert_response :success
    assert_select "svg"
    assert_select "details"
  end

  test "create with valid code enables 2FA and shows recovery codes" do
    get new_two_factor_setup_path

    secret = session[:pending_otp_secret]
    totp = ROTP::TOTP.new(secret)
    valid_code = totp.now

    assert_enqueued_email_with SecurityMailer, :two_factor_changed, args: [ @user, true ] do
      post two_factor_setup_path, params: { code: valid_code, password: "password" }
    end
    assert_response :success

    @user.reload
    assert @user.otp_required?
    assert @user.otp_secret.present?
    assert @user.otp_recovery_codes.present?
    assert_select "[data-modal-locked]"
    assert_select "button", text: "Download .txt"
    assert_select "button", text: "Copy all codes"
    assert_select "a", text: "Done"
  end

  test "create with invalid code re-renders setup" do
    get new_two_factor_setup_path

    post two_factor_setup_path, params: { code: "000000", password: "password" }
    assert_response :unprocessable_entity
    # The page must actually show the flash.now alert, not just set it —
    # this view has no inline flash without the fix, so the message is lost.
    assert_includes response.body, "Invalid code"
  end

  test "create with a wrong password doesn't enable 2FA and keeps the key" do
    get new_two_factor_setup_path
    secret = session[:pending_otp_secret]

    [ { password: "wrong" }, {} ].each do |password|
      post two_factor_setup_path, params: { code: ROTP::TOTP.new(secret).now, **password }
      assert_response :unprocessable_entity
      assert_includes response.body, "Incorrect password."
      assert_includes response.body, secret
      assert_not @user.reload.otp_required?
    end
  end

  test "the code it was set up with doesn't sign in as well" do
    get new_two_factor_setup_path
    code = ROTP::TOTP.new(session[:pending_otp_secret]).now
    post two_factor_setup_path, params: { code: code, password: "password" }

    assert_not @user.reload.verify_otp(code)
  end

  test "two-factor that is on can't be set up again without switching it off" do
    get new_two_factor_setup_path
    secret = session[:pending_otp_secret]
    mine = ROTP::Base32.random
    @user.update!(otp_secret: mine, otp_required: true)

    get new_two_factor_setup_path
    assert_redirected_to edit_profile_path(tab: "security")

    post two_factor_setup_path, params: { code: ROTP::TOTP.new(secret).now }
    assert_redirected_to edit_profile_path(tab: "security")
    assert_equal mine, @user.reload.otp_secret
  end

  test "destroy with correct password disables 2FA" do
    @user.update!(otp_secret: ROTP::Base32.random, otp_required: true)

    assert_enqueued_email_with SecurityMailer, :two_factor_changed, args: [ @user, false ] do
      delete two_factor_setup_path, params: { password: "password" }
    end
    assert_redirected_to edit_profile_path(tab: "security")

    @user.reload
    assert_not @user.otp_required?
    assert_nil @user.otp_secret
  end

  test "destroy with wrong password does not disable 2FA and shows the error inline" do
    @user.update!(otp_secret: ROTP::Base32.random, otp_required: true)

    # Submitted scoped to the profile-form turbo-frame, like the real form.
    delete two_factor_setup_path, params: { password: "wrong" }, headers: { "Turbo-Frame" => "profile-form" }

    # Renders inline instead of redirecting: a redirect here would be chased
    # as a frame request, and the flash would be set but never actually be
    # shown (the toast lives outside the frame Turbo swaps in) — surfacing
    # instead, out of context, on whatever page the user visits next.
    assert_response :unprocessable_entity
    assert_includes response.body, "Incorrect password"

    @user.reload
    assert @user.otp_required?

    # The message must not leak into a later, unrelated page.
    get tools_path
    assert_not_includes response.body, "Incorrect password"
  end
end
