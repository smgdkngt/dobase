# frozen_string_literal: true

require "application_system_test_case"

class AccountSecurityTest < ApplicationSystemTestCase
  test "two-factor challenge toggles heading and accepts a recovery code" do
    user = users(:with_otp)
    codes = user.generate_recovery_codes

    visit new_session_path
    page.driver.browser.manage.add_cookie(name: "workspace", value: "off")
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "password"
    click_on "Sign In"

    assert_selector "h1", text: "Check your authenticator app"
    assert_text "Enter the 6-digit code to continue signing in"
    wait_for_stimulus "recovery-code"

    click_on "Use a recovery code"
    assert_selector "h1", text: "Enter a recovery code"
    assert_text "Enter one of your saved recovery codes to sign in"
    assert_selector "label", text: "Recovery code"

    click_on "Use a 6-digit code"
    assert_selector "h1", text: "Check your authenticator app"

    click_on "Use a recovery code"
    fill_in "Recovery code", with: codes.first
    click_on "Verify"

    assert_selector ".sidebar", wait: 10
    assert_equal User::RECOVERY_CODE_COUNT - 1, user.reload.recovery_codes_remaining
  end

  test "enabling two-factor asks for the password, and a wrong one keeps the key" do
    user = users(:one)
    sign_in_as user
    visit edit_profile_path(tab: "security")
    click_on "Enable"

    find("summary", text: "Can't scan?").click
    secret = find("details code").text
    fill_in "code", with: ROTP::TOTP.new(secret).now
    fill_in "enable_two_factor_password", with: "wrong"
    click_on "Verify and enable"
    assert_text "Incorrect password."
    assert_not user.reload.otp_required?

    find("summary", text: "Can't scan?").click
    assert_equal secret, find("details code").text
    fill_in "code", with: ROTP::TOTP.new(secret).now
    fill_in "enable_two_factor_password", with: "password"
    click_on "Verify and enable"
    assert_button "Copy all codes"
    assert user.reload.otp_required?
  end

  test "regenerating recovery codes locks the profile modal until Done is clicked" do
    user = users(:one)
    sign_in_as user
    user.update!(otp_secret: ROTP::Base32.random, otp_required: true)
    codes = user.generate_recovery_codes
    user.verify_recovery_code(codes.first)

    visit tool_board_path(tools(:project_board))
    find(".sidebar-user-btn").click
    within("#sidebar-user-menu") { click_on "Profile" }

    assert_selector "dialog#profile-modal[open]"
    wait_for_stimulus "modal", "#profile-modal"
    within("#profile-modal") { find("button[data-tab='security']").click }
    within("#profile-modal") { assert_text "Recovery codes: 7 of 8 remaining" }

    within("#profile-modal") do
      fill_in "Enter password to generate new codes", with: "password"
      click_on "Generate new codes"
    end

    assert_selector "dialog#profile-modal[open] [data-modal-locked]"
    within("#profile-modal") do
      assert_text "New recovery codes"
      assert_button "Download .txt"
      assert_button "Copy all codes"
      assert_link "Done"
    end
    assert_no_selector "dialog#profile-modal[open] .modal-header button", visible: true

    find("dialog#profile-modal[open] a", text: "Done").send_keys(:escape)
    assert_selector "dialog#profile-modal[open] [data-modal-locked]"

    within("#profile-modal") { click_on "Done" }
    assert_no_selector "dialog#profile-modal[open] [data-modal-locked]"
    within("#profile-modal") { assert_text "Recovery codes: 8 of 8 remaining" }
    assert_selector "dialog#profile-modal[open] .modal-header button", visible: true

    find("dialog#profile-modal[open] button.tab.active").send_keys(:escape)
    assert_no_selector "dialog#profile-modal[open]"
  end

  test "sessions tab shows device info and signs out all other sessions" do
    user = users(:one)
    sign_in_as user
    other = user.sessions.create!(
      user_agent: "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X) AppleWebKit/605.1.15 Version/18.0 Mobile/15E148 Safari/604.1",
      ip_address: "198.51.100.7",
      last_active_at: 10.minutes.ago
    )

    visit edit_profile_path(tab: "sessions")
    assert_text "Safari on iPhone"
    assert_text "Active now"
    assert_text "Active 10 minutes ago"

    click_on "Sign out all other sessions"
    within("#turbo-confirm-dialog") { click_on "Sign out others" }

    assert_text "All other sessions have been signed out."
    assert_no_text "Safari on iPhone"
    assert_not Session.exists?(other.id)
  end

  test "wrong login password preserves the email address" do
    user = users(:one)

    visit new_session_path
    fill_in "Email", with: user.email_address
    fill_in "Password", with: "wrong-password"
    click_on "Sign In"

    assert_text "Try another email address or password."
    assert_field "Email", with: user.email_address
  end

  test "mobile profile brings active tab into view and stays on the tab after saving" do
    user = users(:one)
    sign_in_as user
    page.driver.browser.manage.window.resize_to(390, 844)

    visit edit_profile_path(tab: "sessions")
    wait_for_stimulus "tabs"

    page.document.synchronize do
      in_view = page.evaluate_script(<<~JS)
        (() => {
          const strip = document.querySelector(".edit-modal-tabs")
          const active = strip?.querySelector(".tab.active")
          if (!strip || !active) return false
          const s = strip.getBoundingClientRect()
          const a = active.getBoundingClientRect()
          return a.left >= s.left - 1 && a.right <= s.right + 1
        })()
      JS
      raise Capybara::ExpectationNotMet, "active tab is not scrolled into view" unless in_view
    end

    visit edit_profile_path(tab: "notifications")
    wait_for_stimulus "tabs"
    select "Mentions and assignments", from: "Notifications"
    click_on "Save"

    assert_current_path edit_profile_path(tab: "notifications")
    assert_selector "button.tab.active[data-tab='notifications']"
    assert_equal "mentions", user.reload.notification_level
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end
end
