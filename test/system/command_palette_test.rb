# frozen_string_literal: true

require "application_system_test_case"

class CommandPaletteTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    sign_in_as(@user)
  end

  test "the Search action focuses the mail search box instead of doing nothing" do
    visit tool_mails_path(tools(:my_mail))
    wait_for_turbo

    find(".menu-search-trigger").click
    within("dialog[data-controller='command-palette']") { find("button[data-hotkey-trigger='/']").click }
    sleep 0.3

    focused = page.evaluate_script("document.activeElement === document.querySelector('input[name=q]')")
    assert focused, "expected the mail search input to be focused"
  end

  test "filtering to only tools hides the empty Actions section header" do
    visit tool_mails_path(tools(:my_mail))
    wait_for_turbo

    find(".menu-search-trigger").click
    within("dialog[data-controller='command-palette']") do
      assert_selector "[data-section='action']", text: /actions/i
      fill_in "Jump to a tool, or search everything...", with: "files"
      assert_no_selector "[data-section='action']", text: /actions/i
      assert_selector "[data-section='tool']", text: /tools/i
    end
  end

  test "typing searches every tool, and Enter opens what was found" do
    visit tool_mails_path(tools(:my_mail))
    wait_for_turbo

    find(".menu-search-trigger").click
    within("dialog[data-controller='command-palette']") do
      fill_in "Jump to a tool, or search everything...", with: "First task"
      assert_selector "[data-search-result]", text: "First task"
      find("input[data-command-palette-target='input']").send_keys(:enter)
    end

    assert_current_path tool_board_path(tools(:project_board)), ignore_query: true
    assert_selector "dialog[open] h2", text: "First task"
  end

  test "a kind with more results shows them all, and the keyboard stays in the field" do
    7.times { |i| columns(:todo).cards.create!(title: "Lemur #{i}", position: 10 + i) }
    visit tool_mails_path(tools(:my_mail))
    wait_for_turbo

    find(".menu-search-trigger").click
    within("dialog[data-controller='command-palette']") do
      fill_in "Jump to a tool, or search everything...", with: "lemur"
      assert_selector "a[data-search-result]", count: 5
      assert_selector "mark", text: "Lemur", count: 5
      click_on "Show all 7 cards"
      assert_selector "a[data-search-result]", count: 7
      assert_selector "a[data-search-result].selected", text: "Lemur"
      assert page.evaluate_script("document.activeElement.matches(\"input[data-command-palette-target='input']\")"),
        "The keyboard went to #{page.evaluate_script('document.activeElement.outerHTML.slice(0, 80)')}"
      find("input[data-command-palette-target='input']").send_keys(:arrow_down, :enter)
    end

    assert_current_path tool_board_path(tools(:project_board)), ignore_query: true
    assert_selector "dialog[open] h2", text: "Lemur"
  end

  test "full tool list stays alphabetical while filtered results order by last visit" do
    @user.collaborations.update_all(last_seen_at: nil)
    tools(:my_todos).collaborators.find_by!(user: @user).update_column(:last_seen_at, 1.minute.ago)
    tools(:my_files).collaborators.find_by!(user: @user).update_column(:last_seen_at, 5.minutes.ago)

    visit tool_mails_path(tools(:my_mail))
    wait_for_turbo

    find(".menu-search-trigger").click
    within("dialog[data-controller='command-palette']") do
      unfiltered = all("a.command-palette-item[data-palette-tool-id]:not([data-when-empty])").map { |el| el["data-palette-tool-id"].to_i }
      assert_equal @user.accessible_tools.order(:name).pluck(:id), unfiltered

      fill_in "Jump to a tool, or search everything...", with: "my"
      assert_no_selector "a.command-palette-item[data-palette-tool-id='#{tools(:project_board).id}']:not(.hidden)"
      filtered = all("a.command-palette-item[data-palette-tool-id]:not([data-when-empty]):not(.hidden)").map { |el| el["data-palette-tool-id"].to_i }
      assert_equal [ tools(:my_mail).id, tools(:my_todos).id, tools(:my_files).id ], filtered.first(3)

      fill_in "Jump to a tool, or search everything...", with: ""
      assert_selector "a.command-palette-item[data-palette-tool-id='#{tools(:project_board).id}']:not(.hidden)"
      restored = all("a.command-palette-item[data-palette-tool-id]:not([data-when-empty])").map { |el| el["data-palette-tool-id"].to_i }
      assert_equal unfiltered, restored
    end
  end
end
