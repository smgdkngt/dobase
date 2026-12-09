# frozen_string_literal: true

require "application_system_test_case"

class ToolAudienceTest < ApplicationSystemTestCase
  setup do
    @owner = users(:one)
    @collaborator = users(:two)
    @private_board = tools(:project_board)
    @shared_board = tools(:shared_board)
  end

  test "sidebar distinguishes shared from private tools and topbar opens collaborators tab with tool title" do
    sign_in_as(@owner)
    visit tool_board_path(@private_board)

    assert_selector "[data-tool-id='#{@shared_board.id}'] .sidebar-tool-shared", visible: :all
    assert_no_selector "[data-tool-id='#{@private_board.id}'] .sidebar-tool-shared", visible: :all

    assert_selector ".tool-topbar .tool-audience-private", visible: :hidden
    assert_no_selector ".tool-topbar .tool-audience-private"
    share_from_the_menu(@private_board)

    within("dialog#edit-tool-modal[open]") do
      assert_selector "#edit-tool-modal-title", text: @private_board.name
      assert_selector "[data-tabs-target='tab'][data-tab='collaborators'].active"
      assert_no_selector "[data-tabs-target='tab'][data-tab='collaborators'] .badge"
    end
  end

  test "shared tool topbar shows dimmed member face that lights up when colleague arrives and opens collaborators" do
    sign_in_as(@owner)
    visit tool_board_path(@shared_board)
    wait_for_stimulus "presence"

    assert_selector ".tool-member-face[data-presence-user-id='#{@collaborator.id}']:not(.presence-face)", visible: :hidden
    assert_no_selector ".tool-topbar .tool-audience"
    assert_selector ".tool-topbar .tool-audience-shared[aria-label='Shared with 1 other']", visible: :hidden
    assert_no_selector ".tool-topbar .presence-facepile[aria-live]"

    using_session("colleague") do
      sign_in_as(@collaborator)
      assert_selector "aside.sidebar"
      page.execute_script("Turbo.visit('#{tool_board_path(@shared_board)}')")
      assert_current_path tool_board_path(@shared_board)
      wait_for_stimulus "presence"
    end

    assert_selector ".tool-member-face.presence-face[data-presence-user-id='#{@collaborator.id}'][aria-label='#{@collaborator.name} is here']"
    assert_selector ".tool-topbar .tool-audience-shared[aria-label='Shared with 1 other. Others here now: #{@collaborator.name}']"

    kept = page.evaluate_script(<<~JS, @collaborator.id)
      (() => {
        const face = document.querySelector(`.tool-member-face[data-presence-user-id="${arguments[0]}"]`)
        const event = new CustomEvent("turbo:before-morph-attribute", {
          bubbles: true,
          cancelable: true,
          detail: { attributeName: "class", mutationType: "updated" }
        })
        face.dispatchEvent(event)
        return event.defaultPrevented
      })()
    JS
    assert kept, "expected turbo:before-morph-attribute to preserve static face class"

    assert_selector ".tool-topbar .tool-audience-shared .tool-member-face.presence-face"
    share_from_the_menu(@shared_board)
    within("dialog#edit-tool-modal[open]") do
      assert_selector "#edit-tool-modal-title", text: @shared_board.name
      assert_selector "[data-tabs-target='tab'][data-tab='collaborators'].active"
      assert_selector "[data-tabs-target='tab'][data-tab='collaborators'] .badge", text: "1"
    end
  end

  test "present overflow member appears once and subtracts from the +N chip" do
    4.times do |i|
      extra = User.create!(first_name: "Colleague", last_name: "#{i}", email_address: "overflow-#{i}@example.com", password: "password123")
      @shared_board.collaborators.create!(user: extra, role: "collaborator")
    end

    sign_in_as(@owner)
    visit tool_board_path(@shared_board)
    wait_for_stimulus "presence"

    assert_selector ".tool-member-face", count: 4, visible: :hidden
    assert_selector ".tool-member-more", text: "+1", visible: :hidden

    using_session("colleague") do
      sign_in_as(@collaborator)
      assert_selector "aside.sidebar"
      page.execute_script("Turbo.visit('#{tool_board_path(@shared_board)}')")
      assert_current_path tool_board_path(@shared_board)
      wait_for_stimulus "presence"
    end

    assert_selector ".presence-face[data-presence-dynamic][aria-label='#{@collaborator.name} is here']"
    assert_selector ".tool-member-more.hidden", visible: :hidden
    assert_selector ".tool-topbar .tool-audience-shared[aria-label='Shared with 5 others. Others here now: #{@collaborator.name}']"
  end

  test "collaborator sees read-only name and visible Leave word on a phone" do
    page.driver.browser.manage.window.resize_to(390, 844)
    sign_in_as(@collaborator)
    visit tool_board_path(@shared_board)

    share_from_the_menu(@shared_board)

    within("dialog#edit-tool-modal[open]") do
      assert_selector "#edit-tool-modal-title", text: @shared_board.name
      click_on "Settings"

      assert_no_selector "input[name='tool[name]']"
      assert_no_button "Save Changes"
      assert_text @shared_board.name
      assert_text "Only owners can rename this tool."

      leave_label = find(".edit-modal-tabs a.tab-danger span", text: "Leave")
      rect = page.evaluate_script("arguments[0].getBoundingClientRect()", leave_label)
      assert_operator rect["width"], :>, 10
      assert_operator rect["height"], :>, 10
    end
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  private

  def share_from_the_menu(tool)
    find(".tool-topbar button[aria-label='More actions for #{tool.name}']").click
    find("[role=menuitem]", text: "Share").click
  end
end
