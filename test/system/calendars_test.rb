# frozen_string_literal: true

require "application_system_test_case"

class CalendarsTest < ApplicationSystemTestCase
  include ActiveJob::TestHelper

  setup do
    @tool = tools(:my_calendar)
    sign_in_as users(:one)
  end

  test "next and previous week move a week at a time west of UTC" do
    in_browser_time_zone("America/New_York") do
      visit tool_calendar_path(@tool, week_start: "2030-01-07")
      wait_for_stimulus "calendar"
      find("button[title^='Next week']").click
      assert_current_path tool_calendar_path(@tool, week_start: "2030-01-14")

      wait_for_stimulus "calendar"
      find("button[title^='Previous week']").click
      assert_current_path tool_calendar_path(@tool, week_start: "2030-01-07")
    end
  end

  test "moving through the weeks keeps the page, and with it a call in the corner" do
    visit tool_calendar_path(@tool, week_start: "2030-01-07")
    wait_for_stimulus "calendar"
    execute_script("window.pageNeverReloaded = true")

    find("button[title^='Next week']").click
    assert_current_path tool_calendar_path(@tool, week_start: "2030-01-14")
    wait_for_stimulus "calendar"
    find("button[title^='Today']").click
    assert_current_path tool_calendar_path(@tool, week_start: Date.current.beginning_of_week(:monday).iso8601)

    assert evaluate_script("window.pageNeverReloaded === true"), "the page was loaded anew"
  end

  test "picking a date goes to its week, with a picker every browser has" do
    visit tool_calendar_path(@tool, week_start: "2030-01-07")
    wait_for_stimulus "calendar"

    # Safari and Firefox have no week picker; every browser has one for dates
    picker = find("input[type=date][data-calendar-target='weekInput']", visible: :all)
    picker.execute_script("this.value = '2030-02-14'; this.dispatchEvent(new Event('change', { bubbles: true }))")

    assert_current_path tool_calendar_path(@tool, week_start: "2030-02-11")
    assert_selector "h1", text: "February 2030"
  end

  test "an event made for another week shows after it is saved" do
    visit tool_calendar_path(@tool, week_start: "2030-01-07")
    wait_for_turbo
    wait_for_stimulus "calendar"

    click_hour_slot("2030-01-11", 10)
    within("dialog#new-event-modal[open]") do
      fill_in "calendars_event[summary]", with: "Dentist"
      find_field("calendars_event[start_time]").set(Time.utc(2030, 1, 30, 10))
      find_field("calendars_event[end_time]").set(Time.utc(2030, 1, 30, 11))
      click_on "Create"
    end

    assert_text "Event created successfully."
    assert_current_path tool_calendar_path(@tool, week_start: "2030-01-28")
    assert_selector "[data-event-id]", text: "Dentist"
  end

  test "on a phone this week opens on today, and another week on its Monday" do
    page.driver.browser.manage.window.resize_to(390, 844)
    visit tool_calendar_path(@tool)
    wait_for_stimulus "calendar"

    # Two days fit beside the hours; today is one of them, wherever in the week it is
    assert_eventually_true("today's column is in view, beside the hours") do
      evaluate_script(<<~JS)
        (() => {
          const today = document.querySelector(".week-header-cell.today").getBoundingClientRect()
          const column = document.querySelector(".week-column.today").getBoundingClientRect()
          const hours = document.querySelector(".time-labels").getBoundingClientRect()
          const beside = box => box.left >= hours.right - 1 && box.right <= window.innerWidth + 1
          return beside(today) && beside(column)
        })()
      JS
    end

    find("button[title^='Next week']").click
    assert_no_selector ".week-header-cell.today"
    wait_for_stimulus "calendar"
    sleep 0.3
    assert_equal 0, evaluate_script("document.querySelector(\"[data-calendar-target='grid']\").scrollLeft")
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  test "a week opens at the start of the day, just under the day names" do
    visit tool_calendar_path(@tool, week_start: "2030-01-07")
    wait_for_stimulus "calendar"

    # 8 AM sits right below the sticky header, not hidden under it (or as far
    # down as a tall window lets it go)
    opened_at = <<~JS
      (() => {
        const grid = document.querySelector("[data-calendar-target='grid']")
        const header = grid.querySelector(".week-head").getBoundingClientRect()
        const slot = grid.querySelector("[data-hour='8']").getBoundingClientRect()
        const scrolledToEnd = grid.scrollTop >= grid.scrollHeight - grid.clientHeight - 1
        return Math.round(slot.top - header.bottom) === 0 || (scrolledToEnd && slot.top > header.bottom)
      })()
    JS
    assert page.document.synchronize { evaluate_script(opened_at) || raise(Capybara::ExpectationNotMet) }
  end

  test "an event changed from its dialog shows on the calendar, and the dialog is gone" do
    event = calendars_calendars(:personal).events.create!(uid: "dentist@dobase", summary: "Dentist",
      starts_at: Time.utc(2030, 1, 8, 14), ends_at: Time.utc(2030, 1, 8, 15))
    visit tool_calendar_path(@tool, week_start: "2030-01-07")
    wait_for_turbo
    wait_for_stimulus "calendar"

    find("[data-event-id='#{event.id}']").click
    within("dialog#event-details-modal[open]") do
      click_on "Edit"
      fill_in "calendars_event[summary]", with: "Dentist, moved"
      click_on "Save Changes"
    end

    # The answer is the calendar's page, which has no such form: that page it is
    assert_selector "[data-event-id='#{event.id}']", text: "Dentist, moved"
    assert_no_selector "dialog#event-details-modal[open]"
    assert_no_text "Content missing"
    assert_text "Event updated successfully."
  end

  test "a failed save shows its errors in the event dialog, and Cancel closes it" do
    event = calendars_calendars(:personal).events.create!(uid: "dentist@dobase", summary: "Dentist",
      starts_at: Time.utc(2030, 1, 8, 14), ends_at: Time.utc(2030, 1, 8, 15))
    visit tool_calendar_path(@tool, week_start: "2030-01-07")
    wait_for_turbo
    wait_for_stimulus "calendar"

    find("[data-event-id='#{event.id}']").click
    within("dialog#event-details-modal[open]") do
      click_on "Edit"
      find_field("calendars_event[end_time]").set(Time.utc(2030, 1, 8, 13))
      click_on "Save Changes"
      assert_text "End must be after the start"
      click_on "Cancel"
    end

    assert_no_selector "dialog#event-details-modal[open]"
    assert_selector "[data-event-id='#{event.id}']", text: "Dentist"
    assert_equal Time.utc(2030, 1, 8, 15), event.reload.ends_at
  end

  test "the repeat options of a new event follow the slot picked in the grid" do
    visit tool_calendar_path(@tool, week_start: "2030-01-07")
    wait_for_turbo
    wait_for_stimulus "calendar"

    click_hour_slot("2030-01-11", 10)
    within("dialog#new-event-modal[open]") do
      select "Weekly", from: "calendars_event[recurrence_frequency]"
      assert_equal [ "FR" ], all("input[name='calendars_event[recurrence_days_of_week][]']", visible: :all).select(&:checked?).map(&:value)
      assert_selector "[data-recurrence-form-target=weekdayLabel]", text: "The 2nd Friday", visible: :all
      assert_checked_field "Never"
    end
  end

  test "Sync now clicked twice refreshes the page once when the sync ends" do
    visit tool_calendar_path(@tool, week_start: "2030-01-07")
    wait_for_stimulus "sync-status"
    execute_script("window.visits = 0; document.addEventListener('turbo:visit', () => window.visits++)")

    2.times do
      find("button[aria-label='More actions for #{@tool.name}']").click
      find(".context-menu [role=menuitem]", text: "Sync now").click
      wait_for_turbo
    end
    assert_selector "[data-sync-status-target='status']", text: "Syncing..."
    assert calendars_accounts(:icloud_account).reload.syncing?

    calendars_accounts(:icloud_account).update!(sync_status: "synced", last_synced_at: Time.current)
    assert_selector "[data-sync-status-target='status']", text: "less than a minute", visible: :all

    # A timer left behind by the first click would visit the page again every second
    sleep 2.5
    assert_equal 1, evaluate_script("window.visits")
  end

  test "all day switches inputs to date, end follows start, and n resets to the next hour" do
    visit tool_calendar_path(@tool, week_start: "2030-01-07")
    wait_for_turbo
    wait_for_stimulus "calendar"

    click_hour_slot("2030-01-11", 10)
    within("dialog#new-event-modal[open]") do
      start_input = find_field("calendars_event[start_time]")
      end_input = find_field("calendars_event[end_time]")
      assert_match(/\A2030-01-11T10:[03]0/, start_input.value)

      start_input.execute_script("this.value = '2030-01-11T14:00'; this.dispatchEvent(new Event('change', { bubbles: true }))")
      assert_equal "2030-01-11T15:00", end_input.value

      check "All day event"
      assert_equal "date", find_field("calendars_event[start_time]")[:type]
      assert_equal "date", find_field("calendars_event[end_time]")[:type]
      assert_equal "2030-01-11", find_field("calendars_event[start_time]").value
      assert_equal "2030-01-11", find_field("calendars_event[end_time]").value

      uncheck "All day event"
      assert_equal "datetime-local", find_field("calendars_event[start_time]")[:type]
      click_on "Cancel"
    end

    assert_no_selector "dialog#new-event-modal[open]"
    find("button[title^='New event']").click
    within("dialog#new-event-modal[open]") do
      assert_equal "datetime-local", find_field("calendars_event[start_time]")[:type]
      assert_not_equal "2030-01-11T14:00", find_field("calendars_event[start_time]").value
    end
  end

  test "a single occurrence of a recurring event can be edited or skipped from its dialog" do
    standup = calendars_calendars(:personal).events.create!(
      uid: "standup-sys@dobase",
      summary: "Standup",
      starts_at: Time.utc(2030, 1, 7, 9, 30),
      ends_at: Time.utc(2030, 1, 7, 9, 45),
      recurrence_frequency: "weekly",
      recurrence_days_of_week: [ "MO", "WE" ],
      recurrence_end_type: "never"
    )

    visit tool_calendar_path(@tool, week_start: "2030-01-07")
    wait_for_turbo
    wait_for_stimulus "calendar"

    find("[data-event-id='#{standup.id}'][data-occurrence='2030-01-09T09:30:00Z']").click
    within("dialog#event-details-modal[open]") do
      click_on "Edit"
      click_on "This event"
      assert_text "Editing this occurrence only."
      fill_in "calendars_event[summary]", with: "Standup (Wed)"
      click_on "Save Changes"
    end

    assert_selector "[data-event-id='#{standup.id}']", text: "Standup (Wed)"
    assert_selector "[data-event-id='#{standup.id}'][data-occurrence='2030-01-07T09:30:00Z']", text: "Standup"

    find("[data-event-id='#{standup.id}'][data-occurrence='2030-01-09T09:30:00Z']").click
    within("dialog#event-details-modal[open]") do
      click_on "Delete"
      click_on "This event"
    end
    if has_selector?("dialog#turbo-confirm-dialog[open]", wait: 2)
      find("dialog#turbo-confirm-dialog[open] button[value='confirm']").click
    end

    assert_no_selector "[data-event-id='#{standup.id}'][data-occurrence='2030-01-09T09:30:00Z']"
    assert_selector "[data-event-id='#{standup.id}'][data-occurrence='2030-01-07T09:30:00Z']", text: "Standup"
  end

  test "on a phone the calendar starts at today with tomorrow beside it" do
    page.driver.browser.manage.window.resize_to(390, 844)
    visit tool_calendar_path(@tool)
    wait_for_stimulus "calendar"

    assert_eventually_true("today is the first day column and tomorrow is beside it") do
      evaluate_script(<<~JS)
        (() => {
          const columns = Array.from(document.querySelectorAll(".week-column"))
          return columns.length === 7 && columns[0].classList.contains("today")
        })()
      JS
    end
  ensure
    page.driver.browser.manage.window.resize_to(1400, 1400)
  end

  private

  # The grid scrolls itself to the current hour when it connects, in a frame of
  # its own. A click sent before that lands on whatever slid under the cursor,
  # which is why this test came and went on CI.
  def click_hour_slot(date, hour)
    selector = ".week-column[data-date='#{date}'] .hour-slot[data-hour='#{hour}']"
    find(selector).execute_script("this.scrollIntoView({ block: 'center' })")
    find(selector).click
    return if has_selector?("dialog#new-event-modal[open]", wait: 3)

    find(selector).click
  end

  def assert_eventually_true(message)
    page.document.synchronize { yield || raise(Capybara::ExpectationNotMet, message) }
  end

  def in_browser_time_zone(zone)
    page.driver.browser.execute_cdp("Emulation.setTimezoneOverride", timezoneId: zone)
    yield
  ensure
    page.driver.browser.execute_cdp("Emulation.setTimezoneOverride", timezoneId: "")
  end
end
