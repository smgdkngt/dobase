require "test_helper"

class SessionsControllerTest < ActionDispatch::IntegrationTest
  setup { @user = User.take }

  test "new" do
    get new_session_path
    assert_response :success
  end

  test "a new installation, with nobody to sign in as, goes to sign-up" do
    User.define_singleton_method(:none?) { true }

    get new_session_path

    assert_redirected_to signup_path
  ensure
    User.singleton_class.remove_method(:none?)
  end

  test "create with valid credentials" do
    post session_path, params: { email_address: @user.email_address, password: "password" }

    assert_redirected_to root_path
    assert cookies[:session_id]
  end

  test "create with invalid credentials" do
    post session_path, params: { email_address: @user.email_address, password: "wrong" }

    assert_redirected_to new_session_path(email_address: @user.email_address)
    assert_nil cookies[:session_id]

    follow_redirect!
    assert_select "input[name=email_address][value=?]", @user.email_address
  end

  test "stale session is rejected and removed" do
    sign_in_as(@user)
    stale_session = Current.session
    stale_session.update_column(:last_active_at, 91.days.ago)

    get edit_profile_path

    assert_redirected_to new_session_path
    assert_not Session.exists?(stale_session.id)
  end

  test "active session updates last_active_at" do
    sign_in_as(@user)
    active_session = Current.session
    active_session.update_column(:last_active_at, 10.minutes.ago)

    get edit_profile_path

    assert_response :success
    assert_operator active_session.reload.last_active_at, :>, 1.minute.ago
  end

  test "destroy" do
    sign_in_as(User.take)

    delete session_path

    assert_redirected_to new_session_path
    assert_empty cookies[:session_id]
  end

  test "deactivated user cannot sign in and existing session is rejected" do
    user = users(:two)
    sign_in_as(user)
    user.update!(deactivated_at: Time.current)
    Current.reset

    get edit_profile_path
    assert_redirected_to new_session_path

    post session_path, params: { email_address: user.email_address, password: "password" }
    assert_redirected_to new_session_path
    assert_equal "This account has been deactivated.", flash[:alert]

    user.reactivate!
    post session_path, params: { email_address: user.email_address, password: "password" }
    assert_redirected_to root_path
  end

  test "deactivated user cannot reset password" do
    user = users(:two)
    token = user.password_reset_token
    user.deactivate!

    assert_enqueued_emails 0 do
      post passwords_path, params: { email_address: user.email_address }
    end

    get edit_password_path(token)
    assert_redirected_to new_session_path
    assert_equal "This account has been deactivated.", flash[:alert]
  end
end
