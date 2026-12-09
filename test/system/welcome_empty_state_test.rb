# frozen_string_literal: true

require "application_system_test_case"

class WelcomeEmptyStateTest < ApplicationSystemTestCase
  setup do
    create_demo_tool_types
  end

  test "desktop empty workspace shows the picker with no flash or tile hint until the first tile opens" do
    ActiveRecord::Base.connection.disable_referential_integrity { User.delete_all }

    visit signup_path
    fill_in "First Name", with: "Ada"
    fill_in "Last Name", with: "Lovelace"
    fill_in "Email", with: "ada@example.com"
    fill_in "Password", with: "a-long-password"
    fill_in "Confirm Password", with: "a-long-password"
    click_on "Create Account"

    assert_selector "[data-controller~='workspace']"
    wait_for_stimulus "workspace"
    assert_selector ".welcome-picker h1", text: "Welcome to Dobase"
    assert_selector ".welcome-picker button.tool-type-card", count: ToolType.enabled.count
    assert_no_selector "#flash .flash"
    assert_no_selector ".workspace-hint"

    within ".welcome-picker" do
      click_on "Board"
    end

    assert_selector ".workspace-tile:not([hidden], [data-leaving])", count: 1
    assert_selector ".workspace-hint", text: "Every tool you open is a tile here"
    assert_equal "Board", User.find_by!(email_address: "ada@example.com").owned_tools.last.name
  end

  test "desktop empty workspace can start with an example workspace" do
    newcomer = User.create!(first_name: "Grace", last_name: "Hopper", email_address: "grace@example.com", password: "password")
    sign_in_as newcomer
    page.driver.browser.manage.delete_cookie("workspace")
    visit workspace_path
    wait_for_stimulus "workspace"

    assert_no_selector ".workspace-hint"
    click_on "Or start with an example workspace"

    assert_selector ".workspace-tile:not([hidden], [data-leaving]) turbo-frame.tile-frame", text: "Product Launch", wait: 15
    assert_selector ".workspace-hint", text: "Every tool you open is a tile here"
  end

  test "mobile empty dashboard creates a tool with one tap" do
    newcomer = User.create!(first_name: "Alan", last_name: "Turing", email_address: "alan@example.com", password: "password")
    sign_in_as newcomer
    visit root_path

    assert_selector ".welcome-picker button.tool-type-card", count: ToolType.enabled.count
    within ".welcome-picker" do
      click_on "Board"
    end

    assert_selector "h1", text: "Board"
  end

  test "add tool modal focuses the first tool type rather than the close button and accepts a blank name" do
    sign_in_as users(:one)
    visit tool_board_path(tools(:project_board))
    wait_for_stimulus "sidebar"

    find(".sidebar .menu-foot-more", match: :first).click
    click_on "Add Tool"

    within "dialog#new-tool-modal[open]" do
      active_id = page.evaluate_script("document.activeElement.id")
      assert_match(/\Anew_tool_tool_type_id_\d+\z/, active_id)

      find("label", text: "Todos").click
      assert_equal "Todos", find("#new_tool_name")["placeholder"]
      click_on "Create"
    end

    assert_selector "h1", text: "Todos"
  end
end
