# frozen_string_literal: true

require "test_helper"

class TwoFactorChallengesControllerTest < ActionDispatch::IntegrationTest
  setup { @user = users(:with_otp) }

  test "new redirects to login without a sign-in waiting for its code" do
    get new_two_factor_challenge_path
    assert_redirected_to new_session_path
  end

  test "new renders verification form after the password" do
    post session_path, params: { email_address: @user.email_address, password: "password" }
    assert_redirected_to new_two_factor_challenge_path

    get new_two_factor_challenge_path
    assert_response :success
    assert_select "input[name=code]"
  end

  test "create with valid TOTP code signs in" do
    post session_path, params: { email_address: @user.email_address, password: "password" }
    follow_redirect!

    valid_code = @user.otp.now
    post two_factor_challenge_path, params: { code: valid_code }

    assert_redirected_to root_path
    assert cookies[:session_id].present?
  end

  test "create with invalid code re-renders form" do
    post session_path, params: { email_address: @user.email_address, password: "password" }
    follow_redirect!

    post two_factor_challenge_path, params: { code: "000000" }
    assert_response :unprocessable_entity
    # The page must actually show the flash.now alert, not just set it —
    # this view has no inline flash without the fix, so the message is lost.
    assert_includes response.body, "Invalid code"
  end

  test "create with valid recovery code signs in and consumes it" do
    codes = @user.generate_recovery_codes

    post session_path, params: { email_address: @user.email_address, password: "password" }
    follow_redirect!

    post two_factor_challenge_path, params: { code: codes.first }

    assert_redirected_to root_path
    assert cookies[:session_id].present?

    # Code should be consumed
    @user.reload
    remaining = JSON.parse(@user.otp_recovery_codes)
    assert_equal codes.length - 1, remaining.length
  end

  test "a secret that can't be decrypted refuses codes, and a recovery code still signs in" do
    codes = @user.generate_recovery_codes
    secret = ROTP::Base32.random
    other_key = ActiveSupport::MessageEncryptor.new(SecureRandom.random_bytes(32))
    User.where(id: @user.id).update_all(otp_secret: other_key.encrypt_and_sign(secret))

    post session_path, params: { email_address: @user.email_address, password: "password" }
    post two_factor_challenge_path, params: { code: ROTP::TOTP.new(secret).now }
    assert_response :unprocessable_entity
    assert_includes response.body, "Invalid code"
    assert_nil cookies[:session_id].presence

    post two_factor_challenge_path, params: { code: codes.first, mode: "recovery" }
    assert_redirected_to root_path
    assert cookies[:session_id].present?
  end

  test "a whole recovery code fits in the field" do
    code = @user.generate_recovery_codes.first
    post session_path, params: { email_address: @user.email_address, password: "password" }
    post two_factor_challenge_path, params: { code: "wrongcode", mode: "recovery" }

    assert_select "input[name=code]:not([inputmode])" do |fields|
      assert_operator fields.first["maxlength"].to_i, :>=, code.length
    end
  end

  test "a code signs in once" do
    code = @user.otp.now
    post session_path, params: { email_address: @user.email_address, password: "password" }
    post two_factor_challenge_path, params: { code: code }
    assert_redirected_to root_path

    reset!
    post session_path, params: { email_address: @user.email_address, password: "password" }
    post two_factor_challenge_path, params: { code: code }
    assert_response :unprocessable_entity
    assert_includes response.body, "Invalid code"
  end

  test "attempts count per account, wherever they come from" do
    count_attempts do
      10.times do |time|
        try_code "000000", from: "198.51.100.#{time + 1}"
        assert_response :unprocessable_entity
      end

      try_code @user.otp.now, from: "198.51.100.99"
      assert_redirected_to new_two_factor_challenge_path
      assert_equal "Too many attempts. Try again later.", flash[:alert]

      travel 16.minutes
      try_code @user.otp.now, from: "198.51.100.99"
      assert_redirected_to root_path
    end
  end

  test "the limit of one account holds up nobody else" do
    other = users(:two)
    other.update!(otp_secret: ROTP::Base32.random, otp_required: true)

    count_attempts do
      10.times { |time| try_code "000000", from: "198.51.100.#{time + 1}" }

      reset!
      post session_path, params: { email_address: other.email_address, password: "password" }, headers: { "REMOTE_ADDR" => "198.51.100.99" }
      post two_factor_challenge_path, params: { code: other.otp.now }, headers: { "REMOTE_ADDR" => "198.51.100.99" }
      assert_redirected_to root_path
    end
  end

  test "a sign-in waiting for its code ends after fifteen minutes" do
    post session_path, params: { email_address: @user.email_address, password: "password" }

    travel 16.minutes
    post two_factor_challenge_path, params: { code: @user.otp.now }
    assert_redirected_to new_session_path
    assert_nil cookies[:session_id].presence
  end

  test "a new password ends a sign-in that was waiting for its code" do
    post session_path, params: { email_address: @user.email_address, password: "password" }
    @user.update!(password: "another password", password_confirmation: "another password")

    post two_factor_challenge_path, params: { code: @user.otp.now }
    assert_redirected_to new_session_path
    assert_nil cookies[:session_id].presence
  end

  test "two-factor set up anew ends a sign-in that was waiting for its code" do
    post session_path, params: { email_address: @user.email_address, password: "password" }
    @user.update!(otp_secret: ROTP::Base32.random)

    post two_factor_challenge_path, params: { code: @user.reload.otp.now }
    assert_redirected_to new_session_path
  end

  test "login redirects to 2FA verify for user with otp_required" do
    post session_path, params: { email_address: @user.email_address, password: "password" }
    assert_redirected_to new_two_factor_challenge_path
    assert_nil cookies[:session_id].presence
  end

  test "invalid recovery code re-renders in recovery mode" do
    post session_path, params: { email_address: @user.email_address, password: "password" }
    follow_redirect!

    post two_factor_challenge_path, params: { code: "wrongcode", mode: "recovery" }

    assert_response :unprocessable_entity
    assert_select "h1", text: "Enter a recovery code"
    assert_select "label[for=code]", text: "Recovery code"
    assert_select "input[name=mode][value=recovery]"
  end

  private

  def try_code(code, from:)
    reset!
    headers = { "REMOTE_ADDR" => from }
    post session_path, params: { email_address: @user.email_address, password: "password" }, headers: headers
    post two_factor_challenge_path, params: { code: code }, headers: headers
  end

  # The test environment's store counts nothing, and a limit keeps the store it was made with
  def count_attempts
    counts = ActiveSupport::Cache::MemoryStore.new
    store = ActionController::Base.cache_store
    store.define_singleton_method(:increment) { |*args, **options| counts.increment(*args, **options) }
    yield
  ensure
    store.singleton_class.remove_method(:increment)
  end
end
