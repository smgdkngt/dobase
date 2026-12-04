# frozen_string_literal: true

require "application_system_test_case"

class AssignedWorkTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    @today = Time.zone.today
    cards(:first_task).update!(due_date: @today - 2, assigned_user: @user)
    todo_items(:pending_one).update!(due_date: @today + 2, assigned_user: @user)
    cards(:second_task).update!(due_date: nil, assigned_user: @user)
    todo_items(:pending_two).update!(due_date: @today + 3, assigned_user: nil)
    sign_in_as(@user)
  end

  test "opens My work from the sidebar, shows grouped items, and navigates to a card" do
    visit tool_board_path(tools(:project_board))
    wait_for_turbo

    within("aside#sidebar") do
      assert_selector "a[href='#{assigned_path}'] .badge-error", text: "1"
      click_on "My work"
    end

    assert_current_path assigned_path
    assert_selector "[data-assigned-group='overdue']", text: "First task"
    assert_selector "[data-assigned-group='next_7_days']", text: "Buy groceries"
    assert_selector "[data-assigned-group='next_7_days']", text: "Call dentist"
    assert_selector "[data-assigned-group='later']", text: "Second task"

    click_on "First task"

    assert_current_path tool_board_path(tools(:project_board)), ignore_query: true
    assert_selector "dialog#card-detail-modal[open] h2", text: "First task"
  end

  test "opens My work from the command palette and filters by assigned to me and due window" do
    visit tool_mails_path(tools(:my_mail))
    wait_for_turbo

    find(".sidebar-jump-pill").click
    within("dialog[data-controller='command-palette']") do
      fill_in "Jump to a tool, or search everything...", with: "My work"
      assert_selector "a.command-palette-item.selected", text: "My work"
      find("input[data-command-palette-target='input']").send_keys(:enter)
    end

    assert_current_path assigned_path
    assert_selector "[data-assigned-group='next_7_days']", text: "Call dentist"

    click_on "Assigned to me"
    assert_no_text "Call dentist"
    assert_selector "[data-assigned-group='next_7_days']", text: "Buy groceries"

    click_on "Overdue"
    assert_selector "[data-assigned-group='overdue']", text: "First task"
    assert_no_selector "[data-assigned-group='next_7_days']"
    assert_no_selector "[data-assigned-group='later']"
  end
end
