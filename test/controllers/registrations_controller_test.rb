# frozen_string_literal: true

require "test_helper"

class RegistrationsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @tool = Tool.create!(name: "Launch Plan", tool_type: tool_types(:board), owner: users(:one))
    @invitation = @tool.invitations.create!(email: "newcomer@example.com", invited_by: users(:one))
  end

  test "signing up through an invitation uses the invited address and joins the tool" do
    get invitation_acceptance_path(token: @invitation.token)
    assert_redirected_to signup_path

    get signup_path
    assert_select ".invitation-context", text: /User One invited you to Launch Plan/
    assert_select "input[name='user[email_address]'][value='newcomer@example.com'][readonly]"

    assert_difference -> { User.count }, 1 do
      post signup_path, params: { user: new_user_params(email_address: "somebody-else@example.com"), altcha: altcha_payload }
    end

    user = User.order(:id).last
    assert_equal "newcomer@example.com", user.email_address
    assert_redirected_to tool_path(@tool)
    assert @tool.accessible_by?(user)
    answer = users(:one).notifications.reload.last
    assert_equal "InvitationAnsweredNotifier", answer.event.type
    assert_includes answer.message, "New Comer accepted your invitation to Launch Plan"
  end

  test "signing up when invited to multiple tools shows all of them and joins every one" do
    second = Tool.create!(name: "Team Docs", tool_type: tool_types(:docs), owner: users(:one))
    second.invitations.create!(email: "newcomer@example.com", invited_by: users(:one))

    get invitation_acceptance_path(token: @invitation.token)
    get signup_path

    assert_select ".invitation-context", text: /User One invited you to collaborate on 2 tools/
    assert_select ".invitation-context", text: /Launch Plan/
    assert_select ".invitation-context", text: /Team Docs/

    assert_difference -> { users(:one).notifications.count }, 1 do
      post signup_path, params: { user: new_user_params, altcha: altcha_payload }
    end

    user = User.find_by!(email_address: "newcomer@example.com")
    assert @tool.accessible_by?(user)
    assert second.accessible_by?(user)
    assert_includes users(:one).notifications.reload.last.message, "accepted your invitations to 2 tools"
  end

  test "sign-up hands out a verification challenge the widget can solve" do
    get altcha_challenge_path

    assert_response :success
    assert_equal %w[algorithm challenge maxnumber salt signature], response.parsed_body.keys.sort
  end

  test "sign-up without a solved verification is refused" do
    get invitation_acceptance_path(token: @invitation.token)

    assert_no_difference -> { User.count } do
      post signup_path, params: { user: new_user_params, altcha: Base64.strict_encode64({ number: 1 }.to_json) }
    end

    assert_response :unprocessable_entity
  end

  test "an expired invitation doesn't open sign-up" do
    get invitation_acceptance_path(token: @invitation.token)
    @invitation.update!(expires_at: 1.minute.ago)

    assert_no_difference -> { User.count } do
      post signup_path, params: { user: new_user_params, altcha: altcha_payload }
    end

    assert_redirected_to login_path
  end

  test "a rate-limited sign-up redirects to the sign-up form instead of erroring" do
    # rate_limit's store defaults to the controller's cache_store, captured
    # once as a plain value when the class body first runs — by then the test
    # environment's null store (which never actually counts anything) is
    # baked in for good, so reassigning Rails.cache later has no effect.
    # Swap in a real store and reload the controller so the limit can trip.
    previous_store = ActionController::Base.cache_store
    ActionController::Base.cache_store = ActiveSupport::Cache::MemoryStore.new
    reload_registrations_controller!

    10.times { post signup_path, params: { user: { email_address: "spam@example.com" } } }

    assert_nothing_raised do
      post signup_path, params: { user: { email_address: "spam@example.com" } }
    end
    assert_redirected_to signup_path
    assert_equal "Too many attempts. Try again later.", flash[:alert]
  ensure
    ActionController::Base.cache_store = previous_store
    reload_registrations_controller!
  end

  test "sign-up keeps the time zone the browser said, in the app's name for it" do
    get invitation_acceptance_path(token: @invitation.token)
    get signup_path
    assert_select "input[type=hidden][name=time_zone][data-time-zone-target=field]"

    post signup_path, params: { user: new_user_params, time_zone: "Europe/Amsterdam", altcha: altcha_payload }

    assert_equal "Amsterdam", User.find_by!(email_address: "newcomer@example.com").timezone
  end

  test "sign-up with a time zone nobody knows keeps the default" do
    get invitation_acceptance_path(token: @invitation.token)

    post signup_path, params: { user: new_user_params, time_zone: "Mars/Olympus_Mons", altcha: altcha_payload }

    assert_equal "UTC", User.find_by!(email_address: "newcomer@example.com").timezone
  end

  test "the first person, who sets the app up, gets their browser's time zone too" do
    # Nobody yet: the test's transaction is rolled back before any key is checked
    ActiveRecord::Base.connection.disable_referential_integrity { User.delete_all }

    get signup_path
    assert_select "input[type=hidden][name=time_zone]"

    post signup_path, params: { user: new_user_params(email_address: "first@example.com"), time_zone: "America/New_York" }

    assert_equal "Eastern Time (US & Canada)", User.find_by!(email_address: "first@example.com").timezone
  end

  test "the sign-up page sends an already signed-in user home" do
    sign_in_as users(:one)

    get signup_path

    assert_redirected_to root_path
  end

  test "the first user becomes an installation admin and later users do not" do
    ActiveRecord::Base.connection.disable_referential_integrity { User.delete_all }

    post signup_path, params: { user: new_user_params(email_address: "owner@example.com") }

    owner = User.find_by!(email_address: "owner@example.com")
    assert owner.admin?
    delete logout_path

    invitation = AccountInvitation.create!(email: "teammate@example.com", invited_by: owner)
    get invitation_acceptance_path(token: invitation.token)
    assert_redirected_to signup_path
    get signup_path

    post signup_path, params: { user: new_user_params(email_address: "ignored@example.com"), altcha: altcha_payload }

    teammate = User.find_by!(email_address: "teammate@example.com")
    assert_not teammate.admin?
    assert_equal "accepted", invitation.reload.status
    assert_redirected_to root_path
    follow_redirect! while response.redirect?
    assert_nil flash[:notice]
  end

  test "signing up as the first user sets no welcome toast over the welcome screen" do
    ActiveRecord::Base.connection.disable_referential_integrity { User.delete_all }

    post signup_path, params: { user: new_user_params(email_address: "first-owner@example.com") }

    assert_redirected_to root_path
    assert_nil flash[:notice]
  end

  test "signing up through an account invitation also accepts the tools waiting for that address" do
    board = tools(:project_board)
    account_invitation = AccountInvitation.create!(email: "teammate@example.com", invited_by: users(:one))
    tool_invitation = board.invitations.create!(email: "teammate@example.com", invited_by: users(:one))

    get invitation_acceptance_path(token: account_invitation.token)
    get signup_path
    assert_select ".invitation-context", text: /User One invited you to Project Board/

    post signup_path, params: { user: new_user_params(email_address: "teammate@example.com"), altcha: altcha_payload }

    teammate = User.find_by!(email_address: "teammate@example.com")
    assert_equal "accepted", account_invitation.reload.status
    assert_equal "accepted", tool_invitation.reload.status
    assert board.accessible_by?(teammate)
    assert_redirected_to tool_path(board)
  end

  test "registration/new redirects to signup" do
    get "/registration/new"

    assert_redirected_to "/signup"
  end

  test "open registration toggled in installation settings opens signup" do
    get signup_path
    assert_redirected_to login_path

    Installation.set_open_registration!(true)

    get signup_path
    assert_response :success
  end

  test "sign-in page says accounts are by invitation when closed and links to sign up when open" do
    get new_session_path
    assert_includes response.body, "Accounts here are by invitation."
    assert_select "a[href='#{signup_path}']", count: 0

    Installation.set_open_registration!(true)

    get new_session_path
    assert_not_includes response.body, "Accounts here are by invitation."
    assert_select "a[href='#{signup_path}']", text: "Sign up"
  end

  test "sign-up form sets password minlength and automatic altcha on submit" do
    get invitation_acceptance_path(token: @invitation.token)
    get signup_path

    assert_select "input[name='user[password]'][minlength='8']"
    assert_select "input[name='user[password_confirmation]'][minlength='8']"
    assert_select "altcha-widget[auto='onsubmit']"
  end

  test "first user validation error re-renders without altcha" do
    ActiveRecord::Base.connection.disable_referential_integrity { User.delete_all }

    post signup_path, params: { user: new_user_params(email_address: "first@example.com").merge(password_confirmation: "mismatch") }

    assert_response :unprocessable_entity
    assert_select "altcha-widget", count: 0
  end

  private

  def reload_registrations_controller!
    Object.send(:remove_const, :RegistrationsController) if Object.const_defined?(:RegistrationsController)
    load Rails.root.join("app/controllers/registrations_controller.rb").to_s
  end

  def new_user_params(email_address: "newcomer@example.com")
    { first_name: "New", last_name: "Comer", email_address: email_address, password: "a-long-password", password_confirmation: "a-long-password" }
  end

  def altcha_payload
    challenge = Altcha::V1.create_challenge(Altcha::V1::ChallengeOptions.new(hmac_key: Rails.application.secret_key_base.first(32), number: 7, max_number: 10))
    Base64.strict_encode64({ algorithm: challenge.algorithm, challenge: challenge.challenge, number: 7, salt: challenge.salt, signature: challenge.signature }.to_json)
  end
end
