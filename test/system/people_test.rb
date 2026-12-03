# frozen_string_literal: true

require "application_system_test_case"

class PeopleTest < ApplicationSystemTestCase
  setup do
    @admin = users(:one)
    @member = users(:two)
    @otp_user = users(:with_otp)
  end

  test "admin manages invitations, deactivation, 2FA reset, and open registration" do
    sign_in_as @admin

    find(".sidebar-user-btn").click
    click_on "People"

    assert_selector "h1", text: "People"
    assert_selector "#person-#{@admin.id}", text: @admin.name
    assert_selector "#person-#{@member.id}", text: @member.name

    fill_in "Email address", with: "priya@example.com"
    click_on "Send invitation"

    assert_selector ".flash-notice", text: "Invitation sent to priya@example.com."
    assert_selector "[id^='account-invitation-']", text: "priya@example.com"

    within "#person-#{@otp_user.id}" do
      assert_text "2FA"
      click_on "Reset 2FA"
    end
    within "#turbo-confirm-dialog" do
      click_on "Reset 2FA"
    end

    assert_selector ".flash-notice", text: "Two-factor authentication reset for #{@otp_user.name}."
    within "#person-#{@otp_user.id}" do
      assert_no_text "Reset 2FA"
    end

    within "#person-#{@member.id}" do
      click_on "Deactivate"
    end
    within "#turbo-confirm-dialog" do
      click_on "Deactivate"
    end

    assert_selector ".flash-notice", text: "#{@member.name} has been deactivated."
    within "#person-#{@member.id}" do
      assert_text "Deactivated"
      click_on "Reactivate"
    end

    assert_selector ".flash-notice", text: "#{@member.name} has been reactivated."
    within "#person-#{@member.id}" do
      assert_no_text "Deactivated"
    end

    click_on "Open registration"
    assert_selector ".flash-notice", text: "Open registration enabled."
    assert_button "Close registration"

    click_on "Close registration"
    assert_selector ".flash-notice", text: "Registration is by invitation only."
    assert_button "Open registration"
  end

  test "sign-in page shows invitation notice when closed and sign-up link when open" do
    visit new_session_path

    assert_text "Accounts here are by invitation."
    assert_no_link "Sign up"

    Installation.set_open_registration!(true)
    visit new_session_path

    assert_no_text "Accounts here are by invitation."
    assert_link "Sign up"
  end
end
