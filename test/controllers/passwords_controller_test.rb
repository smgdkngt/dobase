require "test_helper"

class PasswordsControllerTest < ActionDispatch::IntegrationTest
  setup { @user = users(:one) }

  test "new" do
    get new_password_path
    assert_response :success
  end

  test "create" do
    post passwords_path, params: { email_address: @user.email_address }
    assert_enqueued_email_with PasswordsMailer, :reset, args: [ @user ]
    assert_redirected_to new_session_path

    follow_redirect!
    assert_notice "sent a reset link"
  end

  test "create for an unknown user redirects but sends no mail" do
    post passwords_path, params: { email_address: "missing-user@example.com" }
    assert_enqueued_emails 0
    assert_redirected_to new_session_path

    follow_redirect!
    assert_notice "sent a reset link"
  end

  test "edit" do
    get edit_password_path(@user.password_reset_token)
    assert_response :success
    assert_select "input[name=password][minlength='8']"
    assert_select "input[name=password_confirmation][minlength='8']"
  end

  test "edit with invalid password reset token" do
    get edit_password_path("invalid token")
    assert_redirected_to new_password_path

    follow_redirect!
    assert_notice "reset link is invalid"
  end

  test "update signs the user in, revokes prior sessions, and sends the security mail" do
    prior_session = @user.sessions.create!

    assert_enqueued_email_with SecurityMailer, :password_changed, args: [ @user ] do
      assert_changes -> { @user.reload.password_digest } do
        put password_path(@user.password_reset_token), params: { password: "new_password", password_confirmation: "new_password" }
        assert_redirected_to root_path
      end
    end

    assert_not Session.exists?(prior_session.id)
    assert cookies[:session_id].present?
    assert_equal "Password has been reset.", flash[:notice]
  end

  test "update with two-factor authentication requires verification before signing in" do
    otp_user = users(:with_otp)

    assert_changes -> { otp_user.reload.password_digest } do
      put password_path(otp_user.password_reset_token), params: { password: "new_password", password_confirmation: "new_password" }
      assert_redirected_to new_two_factor_challenge_path
    end

    assert_nil cookies[:session_id].presence
    assert_equal otp_user, User.find_by_token_for(:two_factor_challenge, session[:two_factor_token])
  end

  test "an empty password changes nothing and says so" do
    prior_session = @user.sessions.create!
    token = @user.password_reset_token

    [ { password: "", password_confirmation: "" }, {} ].each do |empty|
      assert_no_enqueued_emails { put password_path(token), params: empty }
      assert_redirected_to edit_password_path(token)
      assert_equal "Password can't be blank", flash[:alert]
    end
    assert Session.exists?(prior_session.id)
    assert cookies[:session_id].blank?
  end

  test "update with non matching passwords" do
    token = @user.password_reset_token
    assert_no_changes -> { @user.reload.password_digest } do
      put password_path(token), params: { password: "password_one", password_confirmation: "password_two" }
      assert_redirected_to edit_password_path(token)
    end

    follow_redirect!
    assert_notice "Password confirmation doesn't match Password"
  end

  private
    def assert_notice(text)
      assert_select "div", /#{text}/
    end
end
