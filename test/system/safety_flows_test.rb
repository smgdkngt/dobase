# frozen_string_literal: true

require "application_system_test_case"

class SafetyFlowsTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    sign_in_as @user
  end

  test "account deletion lives in security danger zone, warns about sole-owned tools, and requires password" do
    visit edit_profile_path
    wait_for_turbo
    wait_for_stimulus "tabs"

    within ".edit-modal-tabs" do
      assert_no_text "Delete"
      click_on "Security"
    end

    within "[data-tabs-target='panel'][data-tab='security']" do
      assert_text "Danger zone"
      click_on "Delete account"
    end

    assert_text "2 tools you are the sole owner of will be deleted for 1 other person."
    assert_link "Make someone owner", href: edit_tool_path(tools(:shared_board), tab: "collaborators")

    fill_in "Current password", with: "wrong-password"
    click_on "Delete account"
    assert_text "Incorrect password."
    assert User.exists?(@user.id)

    fill_in "Current password", with: "password"
    click_on "Delete account"
    assert_current_path new_session_path
    assert_not User.exists?(@user.id)
  end

  test "phone profile has no delete tab in the tab bar" do
    page.driver.browser.manage.window.resize_to(390, 844)
    visit edit_profile_path
    wait_for_turbo

    within ".edit-modal-tabs" do
      assert_no_selector "a[href='#{profile_path}']", visible: :all
    end
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  test "changing email address reveals current password field and requires it" do
    visit edit_profile_path
    wait_for_turbo
    wait_for_stimulus "email-change"

    assert_no_selector "#user_email_current_password", visible: true

    fill_in "Email", with: "updated@example.com"
    assert_selector "#user_email_current_password", visible: true

    fill_in "user_email_current_password", with: "password"
    click_on "Save changes"

    assert_text "Profile updated."
    assert_equal "updated@example.com", @user.reload.email_address
  end

  test "collaborator role changes and removal confirm their impact" do
    tool = tools(:shared_board)
    column = boards(:shared).columns.create!(name: "Doing", position: 0)
    card = column.cards.create!(title: "Assigned work", position: 0, assigned_user: users(:two))

    visit edit_tool_path(tool, tab: "collaborators")
    wait_for_turbo

    within "#collaborator-#{collaborators(:two_shared_board).id}" do
      click_on "Make owner"
    end
    within "dialog#turbo-confirm-dialog[open]" do
      assert_text "Owners can manage collaborators and delete this tool."
      click_on "Make owner"
    end
    assert_text "User Two is now an owner."

    within "#collaborator-#{collaborators(:two_shared_board).id}" do
      click_on "Make collaborator"
    end
    within "dialog#turbo-confirm-dialog[open]" do
      assert_text "They will no longer be able to manage collaborators or delete this tool."
      click_on "Make collaborator"
    end
    assert_text "User Two is now a collaborator."

    within "#collaborator-#{collaborators(:two_shared_board).id}" do
      click_on "Remove"
    end
    within "dialog#turbo-confirm-dialog[open]" do
      assert_text "their 1 card will be unassigned."
      click_on "Remove"
    end
    assert_no_selector "#collaborator-#{collaborators(:two_shared_board).id}"
    assert_nil card.reload.assigned_user
  end

  test "deleting a shared tool shows counts and moves a collaborator off the vanished board" do
    tool = tools(:shared_board)
    column = boards(:shared).columns.create!(name: "Doing", position: 0)
    column.cards.create!(title: "Launch plan", position: 0)

    using_session("colleague") do
      sign_in_as users(:two)
      visit tool_board_path(tool)
      wait_for_turbo
      wait_for_stimulus "notifications", "#sidebar [data-controller~='notifications']"
      page.document.synchronize do
        connected = page.evaluate_script(
          "Stimulus.getControllerForElementAndIdentifier(document.querySelector('#sidebar [data-controller~=\"notifications\"]'), 'notifications')?.connected === true"
        )
        raise Capybara::ExpectationNotMet, "Notifications channel not connected yet" unless connected
      end
      assert_text "Launch plan"
    end

    visit edit_tool_path(tool, tab: "settings")
    wait_for_turbo
    click_on "Delete"
    within "dialog#turbo-confirm-dialog[open]" do
      assert_text "Delete Shared Board (1 card, shared with 1 person)? You can restore it from Trash within 30 days."
      click_on "Delete"
    end
    assert_text "Shared Board moved to trash."

    using_session("colleague") do
      assert_no_current_path tool_board_path(tool), wait: 5
      assert_text "User One deleted Shared Board"
    end
  end
end
