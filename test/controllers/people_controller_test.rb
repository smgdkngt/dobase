# frozen_string_literal: true

require "test_helper"

class PeopleControllerTest < ActionDispatch::IntegrationTest
  setup do
    @admin = users(:one)
    @member = users(:two)
    @otp_user = users(:with_otp)
  end

  test "admin can view people list, pending invitations, and registration setting" do
    invitation = AccountInvitation.create!(email: "priya@example.com", invited_by: @admin)
    sign_in_as @admin

    get people_path

    assert_response :success
    assert_select "#person-#{@admin.id}", text: /#{@admin.name}/
    assert_select "#person-#{@member.id}", text: /#{@member.name}/
    assert_select "#person-#{@otp_user.id}", text: /2FA/
    assert_select "#account-invitation-#{invitation.id}", text: /priya@example.com/
    assert_select "form[action='#{people_registration_path}']"
  end

  test "non-admin is redirected from people page and actions" do
    sign_in_as @member

    get people_path
    assert_redirected_to root_path

    post people_invitations_path, params: { email: "priya@example.com" }
    assert_redirected_to root_path
    assert_not AccountInvitation.exists?(email: "priya@example.com")

    post person_deactivation_path(@otp_user)
    assert_redirected_to root_path
    assert @otp_user.reload.active?

    delete person_two_factor_path(@otp_user)
    assert_redirected_to root_path
    assert @otp_user.reload.otp_required?

    patch people_registration_path, params: { open_registration: "true" }
    assert_redirected_to root_path
    assert_not Installation.open_registration?
  end

  test "access tokens are refused on people endpoints" do
    get people_path, headers: api_headers(@admin, permission: "write"), as: :json
    assert_response :forbidden

    post people_invitations_path, params: { email: "priya@example.com" }, headers: api_headers(@admin, permission: "write"), as: :json
    assert_response :forbidden

    post person_deactivation_path(@member), headers: api_headers(@admin, permission: "write"), as: :json
    assert_response :forbidden

    delete person_two_factor_path(@otp_user), headers: api_headers(@admin, permission: "write"), as: :json
    assert_response :forbidden

    patch people_registration_path, params: { open_registration: "true" }, headers: api_headers(@admin, permission: "write"), as: :json
    assert_response :forbidden
  end

  test "people page is unavailable in demo mode" do
    sign_in_as @admin

    in_demo_mode do
      get people_path
      assert_redirected_to root_path
    end
  end

  test "admin can invite a new colleague by email" do
    sign_in_as @admin

    assert_difference -> { AccountInvitation.count }, 1 do
      assert_enqueued_emails 1 do
        post people_invitations_path, params: { email: "priya@example.com" }
      end
    end

    assert_redirected_to people_path
    invitation = AccountInvitation.find_by!(email: "priya@example.com")
    assert_equal @admin, invitation.invited_by
  end

  test "inviting an existing account is refused" do
    sign_in_as @admin

    assert_no_difference -> { AccountInvitation.count } do
      post people_invitations_path, params: { email: @member.email_address }
    end

    assert_redirected_to people_path
    assert_equal "#{@member.email_address} already has an account.", flash[:alert]
  end

  test "inviting an already pending address is refused" do
    AccountInvitation.create!(email: "priya@example.com", invited_by: @admin)
    sign_in_as @admin

    assert_no_difference -> { AccountInvitation.count } do
      post people_invitations_path, params: { email: "priya@example.com" }
    end

    assert_redirected_to people_path
    assert_equal "Invitation already pending.", flash[:alert]
  end

  test "an invitation that was accepted isn't sent again" do
    accepted = AccountInvitation.create!(email: "priya@example.com", invited_by: @admin, status: "accepted")
    sign_in_as @admin

    assert_no_enqueued_emails { patch people_invitation_path(accepted) }
    assert_redirected_to root_path
    assert_equal "accepted", accepted.reload.status
  end

  test "inviting again after expiry replaces the expired invitation" do
    expired = AccountInvitation.create!(email: "priya@example.com", invited_by: @admin)
    expired.update_column(:expires_at, 1.day.ago)
    sign_in_as @admin

    post people_invitations_path, params: { email: "priya@example.com" }

    assert_redirected_to people_path
    assert AccountInvitation.active.exists?(email: "priya@example.com")
  end

  test "admin can resend and cancel a pending invitation" do
    invitation = AccountInvitation.create!(email: "priya@example.com", invited_by: @admin)
    invitation.update_column(:expires_at, 1.day.from_now)
    sign_in_as @admin

    assert_enqueued_emails 1 do
      patch people_invitation_path(invitation)
    end
    assert_redirected_to people_path
    assert_operator invitation.reload.expires_at, :>, 6.days.from_now

    assert_difference -> { AccountInvitation.count }, -1 do
      delete people_invitation_path(invitation)
    end
    assert_redirected_to people_path
  end

  test "admin can deactivate and reactivate another user" do
    member_session = @member.sessions.create!
    member_token = @member.access_tokens.create!(name: "CLI")
    sign_in_as @admin

    post person_deactivation_path(@member)

    assert_redirected_to people_path
    assert @member.reload.deactivated?
    assert_not Session.exists?(member_session.id)
    assert_not AccessToken.exists?(member_token.id)

    delete person_deactivation_path(@member)

    assert_redirected_to people_path
    assert @member.reload.active?
  end

  test "admin cannot deactivate themselves" do
    sign_in_as @admin

    post person_deactivation_path(@admin)

    assert_redirected_to people_path
    assert @admin.reload.active?
    assert_equal "You cannot deactivate your own account.", flash[:alert]
  end

  test "admin can reset two-factor authentication for another user" do
    @otp_user.generate_recovery_codes
    sign_in_as @admin

    delete person_two_factor_path(@otp_user)

    assert_redirected_to people_path
    @otp_user.reload
    assert_not @otp_user.otp_required?
    assert_nil @otp_user.otp_secret
    assert_nil @otp_user.otp_recovery_codes
  end

  test "admin cannot reset their own two-factor authentication from people" do
    @admin.update!(otp_secret: ROTP::Base32.random, otp_required: true)
    sign_in_as @admin

    delete person_two_factor_path(@admin)

    assert_redirected_to people_path
    assert @admin.reload.otp_required?
  end

  test "admin can toggle open registration on and off" do
    sign_in_as @admin

    patch people_registration_path, params: { open_registration: "true" }
    assert_redirected_to people_path
    assert Installation.open_registration?

    patch people_registration_path, params: { open_registration: "false" }
    assert_redirected_to people_path
    assert_not Installation.open_registration?
  end
end
