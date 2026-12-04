# frozen_string_literal: true

require "application_system_test_case"

class WebPushTest < ApplicationSystemTestCase
  include WebPushTestHelper

  test "tab title displays the unread notification count and clears when read" do
    card = boards(:shared).columns.create!(name: "Doing", position: 0).cards.create!(title: "Ship push", position: 0)
    CardAssignmentNotifier.with(card: card, assigner: users(:two), tool: tools(:shared_board)).deliver(users(:one))

    sign_in_as(users(:one))
    visit tools_path
    wait_for_turbo
    wait_for_stimulus "notifications", "[data-controller~='notifications']"

    assert_match(/\A\(1\) /, page.title)

    page.execute_script(<<~JS)
      const el = document.querySelector("#sidebar-notifications").closest("[data-controller~='notifications']")
      const controller = window.Stimulus.getControllerForElementAndIdentifier(el, "notifications")
      controller.handleNotification({ id: 999, url: "/tools/1/board", message: "Another update", tool_id: null })
    JS

    assert_match(/\A\(2\) /, page.title)

    find("button.sidebar-add-btn[data-notifications-target='trigger']", visible: :all).click
    within("#sidebar-notifications") { click_on "Mark all read" }

    assert_no_match(/\A\(\d+\) /, page.title)
  end

  test "push subscription UI is absent when VAPID keys are not configured" do
    sign_in_as(users(:one))
    visit edit_profile_path(tab: "notifications")
    wait_for_turbo

    assert_no_selector "[data-controller='push-subscription']"
    assert_no_text "Push notifications"
  end

  test "profile notifications shows push controls when VAPID keys are configured" do
    with_vapid_keys do
      sign_in_as(users(:one))
      visit edit_profile_path(tab: "notifications")
      wait_for_turbo

      assert_selector "[data-controller='push-subscription']"
      assert_text "Push notifications"
    end
  end
end
