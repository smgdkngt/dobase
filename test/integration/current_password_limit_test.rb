# frozen_string_literal: true

require "test_helper"

# Every form that asks someone signed in for their password counts its attempts, and
# they count together (CurrentPasswordLimited)
class CurrentPasswordLimitTest < ActionDispatch::IntegrationTest
  include WebPushTestHelper

  LIMIT = 10
  FORMS = {
    "a new password" => ->(password) { patch profile_path, params: { user: { password: "another-one", password_confirmation: "another-one", current_password: password } } },
    "another address" => ->(password) { patch profile_path, params: { user: { email_address: "other@example.com", current_password: password } } },
    "deleting the account" => ->(password) { delete profile_path, params: { password: password } },
    "switching two-factor off" => ->(password) { delete two_factor_setup_path, params: { password: password } },
    "new recovery codes" => ->(password) { post profile_recovery_codes_path, params: { password: password } }
  }.freeze

  # The test environment's store counts nothing, and a limit keeps the store it was
  # made with: this one counts for it while a test runs
  setup do
    @counts = ActiveSupport::Cache::MemoryStore.new
    counts = @counts
    ActionController::Base.cache_store.define_singleton_method(:increment) { |*args, **options| counts.increment(*args, **options) }

    @user = users(:one)
    @user.update!(otp_secret: ROTP::Base32.random, otp_required: true)
    sign_in_as @user
  end

  teardown do
    ActionController::Base.cache_store.singleton_class.remove_method(:increment)
  end

  FORMS.each do |name, form|
    test "#{name}: after too many wrong passwords the right one is refused too" do
      LIMIT.times { instance_exec("wrong", &form) }
      assert_response :unprocessable_entity
      assert_not_includes response.body, "Too many attempts"

      assert_no_changes -> { account } do
        instance_exec("password", &form)
      end
      assert_response :unprocessable_entity
      assert_includes response.body, "Too many attempts. Try again later."

      travel 4.minutes
      assert_changes(-> { account }) { instance_exec("password", &form) } unless name == "deleting the account"
    end
  end

  test "a refusal is said where push notifications are set up too" do
    with_vapid_keys do
      FORMS.each_value do |form|
        instance_exec("wrong", &form)
        assert_response :unprocessable_entity
      end
      LIMIT.times { instance_exec("wrong", &FORMS["new recovery codes"]) }
      FORMS.each_value do |form|
        instance_exec("password", &form)
        assert_includes response.body, "Too many attempts. Try again later."
      end
    end
  end

  test "the forms count together" do
    FORMS.values.cycle.first(LIMIT).each { |form| instance_exec("wrong", &form) }

    FORMS.each_value do |form|
      assert_no_changes(-> { account }) { instance_exec("password", &form) }
      assert_includes response.body, "Too many attempts. Try again later."
    end
  end

  test "switching two-factor on counts them too" do
    @user.reset_two_factor!
    get new_two_factor_setup_path
    key = ROTP::TOTP.new(session[:pending_otp_secret])

    LIMIT.times { post two_factor_setup_path, params: { code: key.now, password: "wrong" } }
    assert_includes response.body, "Incorrect password."

    post two_factor_setup_path, params: { code: key.now, password: "password" }
    assert_response :unprocessable_entity
    assert_includes response.body, "Too many attempts. Try again later."
    assert_not @user.reload.otp_required?
  end

  test "someone else isn't held up" do
    (LIMIT + 1).times { instance_exec("wrong", &FORMS["a new password"]) }
    sign_in_as users(:two)

    assert_changes(-> { users(:two).reload.password_digest }) { instance_exec("password", &FORMS["a new password"]) }
  end

  test "the rest of the profile saves as often as someone likes" do
    (LIMIT + 5).times { |time| patch profile_path, params: { user: { first_name: "Name #{time}" } } }

    assert_equal "Name #{LIMIT + 4}", @user.reload.first_name
  end

  private

  def account
    User.where(id: @user.id).pick(:email_address, :password_digest, :otp_required, :otp_recovery_codes)
  end
end
