# frozen_string_literal: true

require "test_helper"

module Tools
  class CalendarsControllerTest < ActionDispatch::IntegrationTest
    setup do
      sign_in_as users(:one)
      @tool = tools(:my_calendar)
      @personal = calendars_calendars(:personal)
      @work = calendars_calendars(:work)
      @meeting = calendars_events(:meeting)
    end

    test "week view shows the events of the week" do
      get tool_calendar_path(@tool, week_start: @meeting.starts_at.to_date.iso8601)

      assert_response :success
      assert_includes response.body, "Team Meeting"
    end

    test "a sync that went wrong says so above the week, with a way to try again and to the settings" do
      account = calendars_accounts(:icloud_account)
      account.update!(last_synced_at: Time.zone.parse("2026-11-15 09:41"))
      account.mark_sync_error!(::Calendars::Account::AUTHENTICATION_FAILED)

      travel_to(Time.zone.parse("2026-11-15 10:30")) { get tool_calendar_path(@tool) }

      assert_select ".sync-problem[role='alert']" do
        assert_select ".sync-problem-text", text: "Not updated since 09:41: the calendar server didn't accept the username or password."
        assert_select "a[href='#{tool_calendar_sync_path(@tool)}'][data-turbo-method='post']", text: "Try again"
        assert_select "a[href='#{edit_tool_path(@tool, tab: "calendar")}']", text: "Settings"
      end
    end

    test "the reasons a calendar doesn't sync are said in words" do
      {
        "Connection failed: execution expired" => "the calendar server didn't answer in time.",
        "Connection failed: Connection failed: Connection refused - connect(2)" => "the calendar server couldn't be reached. Check the CalDAV URL, or try again later.",
        "Connection failed: getaddrinfo: Name or service not known" => "the server could not be found. Check the CalDAV URL.",
        "Connection failed: certificate verify failed" => "no secure connection to the calendar server could be made.",
        "No CalDAV server found at this address. Check the CalDAV URL." => "the calendar couldn't be synced (No CalDAV server found at this address. Check the CalDAV URL)."
      }.each do |error, words|
        assert_equal words, ::Calendars::ConnectionProblem.in_words(error)
      end
    end

    test "a calendar that syncs, or failed to once, has no strip above the week" do
      get tool_calendar_path(@tool)
      assert_select ".sync-problem", count: 0

      account = calendars_accounts(:icloud_account)
      account.update!(last_synced_at: 15.minutes.ago)
      account.mark_sync_error!("Connection failed: execution expired")
      get tool_calendar_path(@tool)

      assert_select ".sync-problem", count: 0
    end

    test "week view shows the days in the user's time zone" do
      users(:one).update!(timezone: "Eastern Time (US & Canada)")
      # Tuesday 22:00 in New York until 03:00 the next morning
      @personal.events.create!(uid: "night-shift@dobase", summary: "Night shift", starts_at: Time.utc(2030, 1, 9, 3), ends_at: Time.utc(2030, 1, 9, 8))

      # Still Tuesday in New York, Wednesday in UTC
      travel_to Time.utc(2030, 1, 9, 2) do
        sign_in_as users(:one)
        get tool_calendar_path(@tool, week_start: "2030-01-07")
      end

      assert_select ".week-header-cell.today", text: /Tue\s+8/
      assert_match "top: 91.66", css_select(".week-column[data-date='2030-01-08'] [data-event-id]").sole["style"]
      assert_match "top: 0.0%", css_select(".week-column[data-date='2030-01-09'] [data-event-id]").sole["style"]
    end

    test "week view shows all-day events on their dates west of UTC" do
      users(:one).update!(timezone: "Eastern Time (US & Canada)")
      # As synced: DTSTART;VALUE=DATE:20300108 and DTEND;VALUE=DATE:20300109
      @personal.events.create!(uid: "holiday@dobase", summary: "Holiday", all_day: true, starts_at: Time.utc(2030, 1, 8), ends_at: Time.utc(2030, 1, 9))
      @personal.events.create!(uid: "trip@dobase", summary: "Trip", all_day: true, starts_at: Time.utc(2030, 1, 10), ends_at: Time.utc(2030, 1, 14))
      @personal.events.create!(uid: "next-monday@dobase", summary: "Next Monday", all_day: true, starts_at: Time.utc(2030, 1, 14), ends_at: Time.utc(2030, 1, 15))

      get tool_calendar_path(@tool, week_start: "2030-01-07")

      spans = css_select(".all-day-event-span").to_h { |span| [ span.text.strip, span["style"][/grid-column: [^;]+/] ] }
      assert_equal({ "Holiday" => "grid-column: 2 / span 1", "Trip" => "grid-column: 4 / span 4" }, spans)
    end

    test "week view lays out overlapping, short and long events" do
      create = ->(summary, starts, ends) { @personal.events.create!(uid: "#{summary}@dobase", summary: summary, starts_at: starts, ends_at: ends) }
      create.("Design review", Time.utc(2030, 1, 9, 12), Time.utc(2030, 1, 9, 13, 30))
      create.("Call", Time.utc(2030, 1, 9, 12, 30), Time.utc(2030, 1, 9, 13))
      create.("Conference", Time.utc(2030, 1, 9, 9), Time.utc(2030, 1, 11, 17))
      create.("Late", Time.utc(2030, 1, 10, 22), Time.utc(2030, 1, 11))

      get tool_calendar_path(@tool, week_start: "2030-01-07"), headers: { "Accept-Language" => "en-US" }

      # (without the menu a right click shows, which is a template)
      blocks = css_select(".week-column [data-event-id]").to_h { |block| block.css("template").remove; [ block.text.squish, block["style"] ] }
      assert_match "inset-inline-start: calc(0.0% + 2px); width: calc(50.0% - 4px)", blocks["12:00 PM Design review"]
      assert_match "inset-inline-start: calc(50.0% + 2px); width: calc(50.0% - 4px)", blocks["12:30 PM Call"]
      assert_match "height: 2.08", blocks["12:30 PM Call"]
      assert_equal [ "12:00 PM Design review", "12:30 PM Call", "10:00 PM Late" ], blocks.keys
      assert_select ".all-day-event-span", text: "9:00 AM Conference" do |spans|
        assert_match "grid-column: 3 / span 3", spans.sole["style"]
      end
      assert_equal [ "12 AM", "1 AM", "11 AM", "12 PM", "11 PM" ], css_select(".time-label").map { |label| label.text.strip }.values_at(0, 1, 11, 12, 23)
    end

    test "on the 24-hour clock the week's hours and events go by it" do
      @personal.events.create!(uid: "late@dobase", summary: "Late", starts_at: Time.utc(2030, 1, 10, 22), ends_at: Time.utc(2030, 1, 11))

      get tool_calendar_path(@tool, week_start: "2030-01-07"), headers: { "Accept-Language" => "en-GB" }

      assert_equal [ "00:00", "01:00", "11:00", "12:00", "23:00" ], css_select(".time-label").map { |label| label.text.strip }.values_at(0, 1, 11, 12, 23)
      assert_select ".week-column [data-event-id]", text: /22:00\s+Late/
    end

    test "the new event form repeats on the start's weekday and never ends, until told otherwise" do
      travel_to Time.utc(2030, 1, 9, 10, 30) do
        sign_in_as users(:one)
        get tool_calendar_path(@tool)
      end

      assert_select "#new-event-modal" do
        assert_select "input[name='calendars_event[recurrence_end_type]'][checked]" do |radios|
          assert_equal [ "never" ], radios.map { |radio| radio["value"] }
        end
        assert_select "input[name='calendars_event[recurrence_days_of_week][]'][checked]" do |days|
          assert_equal [ "WE" ], days.map { |day| day["value"] }
        end
        assert_select "[data-recurrence-form-target=weekdayLabel]", text: "The 2nd Wednesday"
      end
    end

    test "the new event form offers only calendars that take new events" do
      @personal.update!(read_only: true)

      get tool_calendar_path(@tool)

      assert_select "#new-event-modal select[name='calendars_event[calendar_id]'] option" do |options|
        assert_equal [ [ "", nil ], [ "Work", "selected" ] ], options.map { |option| [ option.text, option["selected"] ] }
      end
    end

    test "week view sends owners without an account to the account setup" do
      tool = Tool.create!(name: "Unconnected", tool_type: tool_types(:calendar), owner: users(:one))

      get tool_calendar_path(tool)

      assert_redirected_to new_tool_calendar_account_path(tool)
    end

    test "week view tells collaborators the owner hasn't connected a calendar account yet" do
      tool = Tool.create!(name: "Team Calendar", tool_type: tool_types(:calendar), owner: users(:one))
      tool.collaborators.create!(user: users(:two), role: "collaborator")
      sign_in_as users(:two)

      get tool_path(tool)
      assert_redirected_to tool_calendar_path(tool)
      follow_redirect!

      assert_response :success
      assert_select "h1", "Team Calendar"
      assert_select "div", text: "The owner of Team Calendar hasn't connected a calendar account yet. Once they have, the calendar shows up here."
    end

    test "creating an event redirects to the calendar, on the week the event is in" do
      post tool_calendar_events_path(@tool), params: {
        calendars_event: { calendar_id: @work.id, summary: "Dentist", start_time: "2030-01-08T14:00", end_time: "2030-01-08T15:00", recurrence_frequency: "none" }
      }

      assert_redirected_to tool_calendar_path(@tool, week_start: "2030-01-07")
      assert_equal "Event created successfully.", flash[:notice]
      assert_enqueued_with job: PushEventJob, args: [ @work.events.find_by!(summary: "Dentist").id, :create ]
    end

    test "creating an event on a read-only calendar shows the form again" do
      @work.update!(read_only: true)

      assert_no_difference -> { ::Calendars::Event.count } do
        post tool_calendar_events_path(@tool), params: {
          calendars_event: { calendar_id: @work.id, summary: "Dentist", start_time: "2030-01-08T14:00", end_time: "2030-01-08T15:00" }
        }
      end

      assert_response :unprocessable_entity
      assert_includes response.body, "Calendar is read-only"
    end

    test "the event form names fields in its errors as its labels do" do
      post tool_calendar_events_path(@tool), params: {
        calendars_event: { calendar_id: @work.id, summary: "", start_time: "2030-01-08T15:00", end_time: "2030-01-08T14:00" }
      }

      assert_response :unprocessable_entity
      assert_select ".flash-error li", text: "Title can't be blank"
      assert_select ".flash-error li", text: "End must be after the start"
      assert_select "label[for$='calendars_event_summary']", text: "Title"
      assert_select "label[for$='calendars_event_end_time']", text: "End"
    end

    test "deleting an event redirects to the calendar" do
      delete tool_calendar_event_path(@tool, @meeting)

      assert_redirected_to tool_calendar_path(@tool)
      assert_not ::Calendars::Event.exists?(@meeting.id)
      assert_enqueued_jobs 1, only: DeleteCalendarEventJob
    end

    test "the calendar says so when the server turned the login down" do
      calendars_accounts(:icloud_account).mark_sync_error!(::Calendars::Account::AUTHENTICATION_FAILED)

      get tool_calendar_path(@tool)

      assert_select "[role=status][title=?]", "The calendar server didn't accept the username or password", text: "Login failed"
    end

    test "syncing redirects to the calendar, or answers turbo streams with ok" do
      post tool_calendar_sync_path(@tool)
      assert_redirected_to tool_calendar_path(@tool)

      post tool_calendar_sync_path(@tool), headers: { "Accept" => "text/vnd.turbo-stream.html, text/html" }
      assert_response :ok

      assert_enqueued_jobs 2, only: SyncCalendarsJob
    end

    test "on a phone the calendar starts at today even on a Sunday" do
      travel_to Time.utc(2030, 1, 13, 12) do
        sign_in_as users(:one)
        get tool_calendar_path(@tool), headers: { "User-Agent" => "Mozilla/5.0 (iPhone; CPU iPhone OS 18_0 like Mac OS X)" }
      end

      assert_response :success
      dates = css_select(".week-column").map { |col| col["data-date"] }
      assert_equal %w[2030-01-13 2030-01-14 2030-01-15 2030-01-16 2030-01-17 2030-01-18 2030-01-19], dates
      assert_select ".calendar-layout[data-calendar-rolling-value='true']"
    end

    test "start param opens a rolling seven-day view starting on that date" do
      get tool_calendar_path(@tool, start: "2030-01-13")

      assert_response :success
      dates = css_select(".week-column").map { |col| col["data-date"] }
      assert_equal %w[2030-01-13 2030-01-14 2030-01-15 2030-01-16 2030-01-17 2030-01-18 2030-01-19], dates
      assert_select ".calendar-layout[data-calendar-rolling-value='true']"
    end

    test "recurring event blocks carry data-occurrence and offer this or all in their menu" do
      standup = @personal.events.create!(
        uid: "standup-grid@dobase",
        summary: "Standup",
        starts_at: Time.utc(2030, 1, 7, 9, 30),
        ends_at: Time.utc(2030, 1, 7, 9, 45),
        recurrence_frequency: "weekly",
        recurrence_days_of_week: [ "MO", "WE" ],
        recurrence_end_type: "never"
      )

      get tool_calendar_path(@tool, week_start: "2030-01-07")

      assert_response :success
      blocks = css_select(".week-column [data-event-id='#{standup.id}']")
      assert_equal 2, blocks.size
      assert_equal %w[2030-01-07T09:30:00Z 2030-01-09T09:30:00Z], blocks.map { |b| b["data-occurrence"] }
      assert_includes blocks.first.inner_html, "Edit this event"
      assert_includes blocks.first.inner_html, "Edit all events"
      assert_includes blocks.first.inner_html, "Delete this event"
      assert_includes blocks.first.inner_html, "Delete all events"
    end

    test "a daily event that lasts for ages shows its week without going through all of them" do
      @personal.events.create!(
        uid: "ages@dobase", summary: "Ages", starts_at: Time.utc(1000, 1, 1, 9), ends_at: Time.utc(9000, 1, 1, 9),
        recurrence_frequency: "daily", recurrence_end_type: "never"
      )

      Timeout.timeout(8) { get tool_calendar_path(@tool, week_start: "2029-01-01") }
      assert_response :success
    end

    test "a repeating event that runs past midnight shows on the week it ends in, also over New Year" do
      party = @personal.events.create!(
        uid: "new-year@dobase", summary: "New Year's Eve",
        starts_at: Time.utc(2028, 12, 31, 21), ends_at: Time.utc(2029, 1, 1, 2),
        recurrence_frequency: "yearly", recurrence_end_type: "never"
      )

      # Sunday 31 December until Monday 1 January, which starts a week
      get tool_calendar_path(@tool, week_start: "2029-01-01")
      assert_select ".week-column [data-event-id='#{party.id}']", count: 1

      get tool_calendar_path(@tool, week_start: "2028-12-25")
      assert_select ".week-column [data-event-id='#{party.id}']", count: 1

      # A year later it is on two days of one week
      get tool_calendar_path(@tool, week_start: "2029-12-31")
      assert_select ".week-column [data-event-id='#{party.id}']", count: 2
    end

    test "a repeating event that ended as the week began is not in it" do
      late = @personal.events.create!(
        uid: "late@dobase", summary: "Late shift", starts_at: Time.utc(2030, 1, 6, 22), ends_at: Time.utc(2030, 1, 7),
        recurrence_frequency: "weekly", recurrence_days_of_week: [ "SU" ], recurrence_end_type: "never"
      )

      get tool_calendar_path(@tool, start: "2030-01-07")
      assert_select ".week-column [data-event-id='#{late.id}']", count: 1
    end
  end
end
