# frozen_string_literal: true

require "application_system_test_case"

class NarrowWindowTest < ApplicationSystemTestCase
  setup do
    @user = users(:one)
    sign_in_as(@user)
  end

  teardown do
    page.driver.browser.execute_cdp("Emulation.clearDeviceMetricsOverride")
  end

  test "on a phone the bar's search opens the search itself" do
    window 390, 844
    visit tool_path(tools(:my_todos))
    wait_for_stimulus "mobile-sidebar"

    within(".mobile-bottom-bar") { click_on "Search everything" }

    assert_selector "dialog[open] input[data-command-palette-target='input']"
    assert_no_selector ".sidebar.open"
  end

  test "on a phone the account menu opens inside the screen" do
    window 390, 844
    visit tool_path(tools(:my_todos))
    wait_for_stimulus "mobile-sidebar"

    find(".mobile-bottom-bar button[popovertarget='sidebar-user-menu']").click
    assert_selector "#sidebar-user-menu", text: "Sign Out"
    assert_within_screen "#sidebar-user-menu"
  end

  test "on a phone the menu button has a dot while a tool in the menu has something new" do
    @user.collaborations.update_all(last_seen_at: 1.minute.from_now)
    @user.collaborations.find_by!(tool: tools(:shared_board)).update_columns(last_seen_at: 1.hour.ago)
    Chats::Message.create!(chat: Chats::Chat.create!(tool: tools(:shared_board)), user: users(:two), body: "Hi")
    window 390, 844

    visit tool_path(tools(:my_todos))
    assert_menu_dot true

    visit tool_path(tools(:shared_board))
    visit tool_path(tools(:my_todos))
    assert_menu_dot false

    page.execute_script(<<~JS)
      document.querySelector("[data-sidebar-tool-link][href='#{tool_path(tools(:my_docs))}']").setAttribute("data-unread", "")
    JS
    assert_menu_dot true
  end

  test "on a phone the menu starts with the tools you were in last, and goes back to one" do
    @user.collaborations.update_all(last_seen_at: 1.day.ago)
    window 390, 844
    [ :shared_board, :my_docs, :my_files, :my_todos ].each do |tool|
      visit tool_path(tools(tool))
      wait_for_turbo
    end

    find(".mobile-bottom-bar button[aria-label='Menu']").click
    assert_selector ".sidebar.open"

    within ".sidebar.open .sidebar-recent" do
      assert_selector ".menu-recent-item", minimum: 3
      assert_equal [ "My Files", "My Documents", "Shared Board" ], all(".menu-recent-item").map(&:text).first(3).map(&:strip)
      assert_no_selector ".menu-recent-item", text: "My Todos"
      click_on "My Documents"
    end

    assert_current_path tool_path(tools(:my_docs)), ignore_query: true
    assert_no_selector ".sidebar.open"
  end

  test "a tablet held upright has the menu beside the page and no bottom bar" do
    window 820, 1180
    visit tool_path(tools(:my_todos))
    wait_for_stimulus "mobile-sidebar"

    assert_no_selector ".mobile-bottom-bar"
    assert_no_selector ".sidebar-recent"
    sidebar = rect(".sidebar")
    main = rect(".main-content")
    assert_equal 0, sidebar["left"]
    assert_equal 0, sidebar["top"]
    assert_equal 240, sidebar["width"]
    assert_equal 240, main["left"]

    within ".sidebar" do
      assert_selector ".sidebar-jump-pill", text: "Jump to…"
      assert_selector "button[popovertarget='sidebar-notifications']"
      click_on "My Documents"
    end
    assert_current_path tool_path(tools(:my_docs)), ignore_query: true
    assert_equal 240, rect(".main-content")["left"]
  end

  private

  def window(width, height)
    page.driver.browser.execute_cdp("Emulation.setDeviceMetricsOverride", width: width, height: height, deviceScaleFactor: 1, mobile: false)
  end

  def rect(selector)
    find(selector).evaluate_script("(({ left, right, top, width }) => ({ left, right, top, width }))(this.getBoundingClientRect())")
  end

  def assert_within_screen(selector)
    box = rect(selector)
    assert_operator box["left"], :>=, 0
    assert_operator box["right"], :<=, page.evaluate_script("window.innerWidth")
  end

  def assert_menu_dot(shown)
    page.document.synchronize(5) do
      display = page.evaluate_script(%(getComputedStyle(document.querySelector(".mobile-bottom-bar-menu"), "::after").display))
      raise Capybara::ExpectationNotMet, "the menu's dot is #{display}" unless (display != "none") == shown
    end
  end
end
