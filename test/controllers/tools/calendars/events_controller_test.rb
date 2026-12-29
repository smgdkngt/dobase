# frozen_string_literal: true

require "test_helper"

module Tools
  module Calendars
    class EventsControllerTest < ActionDispatch::IntegrationTest
      setup do
        sign_in_as users(:one)
        @tool = tools(:my_calendar)
        @meeting = calendars_events(:meeting)
      end

      test "update moves an event to another calendar of the same account" do
        patch tool_calendar_event_path(@tool, @meeting), params: {
          calendars_event: { calendar_id: calendars_calendars(:work).id, summary: "Renamed", recurrence_frequency: "none" }
        }

        assert_redirected_to calendar_path_showing(@meeting)
        assert_equal [ "Renamed", calendars_calendars(:work) ], [ @meeting.reload.summary, @meeting.calendar ]
        assert_enqueued_with job: PushEventJob, args: [ @meeting.id, :move ]
      end

      test "an update in the same calendar pushes the change" do
        patch tool_calendar_event_path(@tool, @meeting), params: {
          calendars_event: { calendar_id: @meeting.calendar_id, summary: "Renamed" }
        }

        assert_redirected_to calendar_path_showing(@meeting)
        assert_enqueued_with job: PushEventJob, args: [ @meeting.id, :update ]
      end

      test "an event in a read-only calendar offers no way to change it, in the week, on its page or by its address" do
        edit, page = edit_tool_calendar_event_path(@tool, @meeting), tool_calendar_event_path(@tool, @meeting)
        offered = -> do
          [ tool_calendar_path(@tool, week_start: @meeting.first_day), page ].map do |path|
            get path
            assert_response :success
            [ response.body.include?(edit), response.body.match?(/data-turbo-method="delete"[^>]*href="#{page}"|href="#{page}"[^>]*data-turbo-method="delete"/) ]
          end
        end
        assert_equal [ [ true, true ], [ true, true ] ], offered.call

        @meeting.calendar.update!(read_only: true)
        assert_equal [ [ false, false ], [ false, false ] ], offered.call

        get edit
        assert_redirected_to page
        assert_no_difference -> { ::Calendars::Event.count } do
          delete page
        end
        assert_redirected_to page
        follow_redirect!
        assert_match "Calendar is read-only", response.body
      end

      test "a failed update offers only calendars that take events" do
        calendars_calendars(:work).update!(read_only: true)

        patch tool_calendar_event_path(@tool, @meeting), params: {
          calendars_event: { summary: "Backwards", start_time: "2030-01-08T15:00", end_time: "2030-01-08T14:00" }
        }

        assert_response :unprocessable_entity
        assert_select "select[name='calendars_event[calendar_id]'] option" do |options|
          assert_equal [ "", "Personal" ], options.map(&:text)
        end
      end

      test "the edit form cancels by closing the event dialog, or on its own page by going back to the calendar" do
        get edit_tool_calendar_event_path(@tool, @meeting), headers: { "Turbo-Frame" => "event_modal_content" }
        assert_select "form:not([data-turbo-frame]) button[type=button][data-action='click->modal#close']", text: "Cancel"

        get edit_tool_calendar_event_path(@tool, @meeting)
        assert_select "a[href='#{tool_calendar_path(@tool)}'][data-turbo-frame='_top']", text: "Cancel"
      end

      test "an event shows in a card with a way back on a page of its own, and bare in the event dialog" do
        get tool_calendar_event_path(@tool, @meeting)
        assert_select ".card .event-details"
        assert_select "a[href=?]", tool_calendar_path(@tool, week_start: @meeting.first_day), text: "Back to calendar"
        assert_select "a[data-turbo-frame='_top']", text: "Edit"

        get tool_calendar_event_path(@tool, @meeting), headers: { "X-Requested-With" => "XMLHttpRequest" }
        assert_select ".card", count: 0
        assert_select "button[data-action='click->modal#close']", text: "Close"
        assert_select "a[data-turbo-frame='event_modal_content']", text: "Edit"

        get edit_tool_calendar_event_path(@tool, @meeting)
        assert_select ".card .event-edit-form"
      end

      test "alerts are chosen in the form, one select each and one more to add one, and shown with the event" do
        Time.use_zone(users(:one).timezone || "UTC") { @meeting.update!(reminders: [ 15, 75 ]) }

        get edit_tool_calendar_event_path(@tool, @meeting)
        assert_select "select[name='calendars_event[reminders][]']", count: 3
        assert_select "select[name='calendars_event[reminders][]'] option[selected][value='15']", text: "15 minutes before"
        assert_select "select[name='calendars_event[reminders][]'] option[selected][value='75']", text: "1 hour 15 minutes before"

        patch tool_calendar_event_path(@tool, @meeting), params: { calendars_event: { reminders: [ "", "15", "", "1d" ] } }
        assert_equal [ 15, 1440 ], @meeting.reload.reminders

        get tool_calendar_event_path(@tool, @meeting)
        assert_select ".event-details", text: /15 minutes before · 1 day before/
      end

      test "update can't move an event to a calendar of another tool" do
        foreign_calendar = calendars_accounts(:pending_account).calendars.create!(name: "Theirs", remote_id: "/theirs/")

        patch tool_calendar_event_path(@tool, @meeting), params: { calendars_event: { calendar_id: foreign_calendar.id } }

        assert_redirected_to root_path
        assert_equal calendars_calendars(:personal), @meeting.reload.calendar
        assert_no_enqueued_jobs only: PushEventJob
      end

      test "the calendar page answers a form's redirect with a refresh, or with the week the redirect names" do
        stream = { "Accept" => "text/vnd.turbo-stream.html, text/html, application/xhtml+xml" }

        get tool_calendar_path(@tool), headers: stream
        assert_equal "text/vnd.turbo-stream.html", response.media_type
        assert_select "turbo-stream[action=refresh]"

        get tool_calendar_path(@tool, week_start: "2030-01-28"), headers: stream
        assert_equal "text/html", response.media_type
        assert_select "h1", text: /Jan.*Feb 2030/
      end

      test "a change goes back to the week it was made from while the event shows there" do
        viewed = { "Referer" => tool_calendar_url(@tool, week_start: "2030-01-07") }
        trip = calendars_calendars(:personal).events.create!(uid: "trip@dobase", summary: "Trip",
          starts_at: Time.utc(2030, 1, 4, 9), ends_at: Time.utc(2030, 1, 9, 17))
        standup = calendars_calendars(:personal).events.create!(uid: "standup@dobase", summary: "Standup",
          starts_at: Time.utc(2029, 6, 4, 9), ends_at: Time.utc(2029, 6, 4, 10), recurrence_frequency: "weekly")

        # Began the week before, still going in the one being looked at
        patch tool_calendar_event_path(@tool, trip), params: { calendars_event: { summary: "Long trip" } }, headers: viewed
        assert_redirected_to tool_calendar_path(@tool, week_start: "2030-01-07")

        # A series started long ago: the week it was opened from, not the one it started in
        patch tool_calendar_event_path(@tool, standup), params: { calendars_event: { summary: "Daily" } }, headers: viewed
        assert_redirected_to tool_calendar_path(@tool, week_start: "2030-01-07")

        # Moved out of the week: follow it
        patch tool_calendar_event_path(@tool, trip), params: {
          calendars_event: { start_time: "2030-02-13T09:00", end_time: "2030-02-13T17:00" }
        }, headers: viewed
        assert_redirected_to tool_calendar_path(@tool, week_start: "2030-02-11")

        delete tool_calendar_event_path(@tool, trip), headers: viewed
        assert_redirected_to tool_calendar_path(@tool, week_start: "2030-01-07")
      end

      # A calendar that is a tile of the workspace's page sends its forms from the workspace's
      # address and says where it is in X-Tile-Address. A stream that refreshes "the page"
      # would refresh the workspace and leave the tile as it was, so a tile always goes
      # back to a week by name, which is drawn into the tile.
      test "a change in a tile goes back to the tile's week, this week too" do
        this_week = Date.current.beginning_of_week(:monday)
        tile = { "Referer" => workspace_url, "X-Tile" => "1", "Turbo-Frame" => "tile-abc123",
                 "X-Tile-Address" => tool_calendar_path(@tool) }
        noon = Time.zone.now.change(hour: 12)

        post tool_calendar_events_path(@tool), params: { calendars_event: {
          summary: "Lunch", start_time: noon.iso8601, end_time: (noon + 1.hour).iso8601
        } }, headers: tile
        assert_redirected_to tool_calendar_path(@tool, week_start: this_week.iso8601)

        lunch = @tool.calendar_account.events.find_by!(summary: "Lunch")
        patch tool_calendar_event_path(@tool, lunch), params: { calendars_event: { summary: "Long lunch" } }, headers: tile
        assert_redirected_to tool_calendar_path(@tool, week_start: this_week.iso8601)

        # A tile looking at another week stays on it while the event shows there
        trip = calendars_calendars(:personal).events.create!(uid: "trip@dobase", summary: "Trip",
          starts_at: Time.utc(2030, 1, 8, 9), ends_at: Time.utc(2030, 1, 8, 17))
        patch tool_calendar_event_path(@tool, trip), params: { calendars_event: { summary: "Long trip" } },
          headers: tile.merge("X-Tile-Address" => tool_calendar_path(@tool, week_start: "2030-01-07"))
        assert_redirected_to tool_calendar_path(@tool, week_start: "2030-01-07")
      end

      test "the edit form shows the times of an event, and the days of an all-day event" do
        users(:one).update!(timezone: "Eastern Time (US & Canada)")
        holiday = calendars_calendars(:personal).events.create!(uid: "holiday@dobase", summary: "Holiday", all_day: true,
          starts_at: Time.utc(2030, 1, 8), ends_at: Time.utc(2030, 1, 10))

        get edit_tool_calendar_event_path(@tool, @meeting)
        meeting_start = @meeting.starts_at.in_time_zone("Eastern Time (US & Canada)")
        assert_select "input[name='calendars_event[start_time]'][value=?]", meeting_start.strftime("%Y-%m-%dT%H:%M:%S")

        get edit_tool_calendar_event_path(@tool, holiday)
        assert_select "input[type='date'][name='calendars_event[start_time]'][value='2030-01-08']"
        assert_select "input[type='date'][name='calendars_event[end_time]'][value='2030-01-09']"
      end

      test "creating an all-day event with bare date strings saves the inclusive dates" do
        post tool_calendar_events_path(@tool), params: {
          calendars_event: { summary: "Offsite", all_day: "1", start_time: "2030-01-08", end_time: "2030-01-10" }
        }

        assert_redirected_to tool_calendar_path(@tool, week_start: "2030-01-07")
        offsite = @tool.calendar_account.events.find_by!(summary: "Offsite")
        assert offsite.all_day?
        assert_equal [ Date.new(2030, 1, 8), Date.new(2030, 1, 10) ], [ offsite.first_day, offsite.last_day ]

        post tool_calendar_events_path(@tool), params: {
          calendars_event: { summary: "Backwards", all_day: "1", start_time: "2030-01-10", end_time: "2030-01-09" }
        }
        assert_response :unprocessable_entity
      end

      test "event show displays organizer and attendees with status badges" do
        @meeting.update!(
          organizer_name: "Rachel Kim",
          organizer_email: "rachel@example.com",
          attendees: [
            { "name" => "Rachel Kim", "email" => "rachel@example.com", "status" => "accepted" },
            { "name" => "Sam Lee", "email" => "sam@example.com", "status" => "tentative" },
            { "email" => "pat@example.com", "status" => "declined" },
            { "name" => "Alex", "email" => "alex@example.com", "status" => "needs-action" }
          ]
        )

        get tool_calendar_event_path(@tool, @meeting)

        assert_response :success
        assert_select ".event-details", text: /Organizer/
        assert_select ".event-details", text: /Rachel Kim.*rachel@example\.com/
        assert_select ".event-details", text: /Attendees \(4\)/
        assert_select ".event-details", text: /Accepted/
        assert_select ".event-details", text: /Tentative/
        assert_select ".event-details", text: /Declined/
        assert_select ".event-details", text: /Pending/
      end

      test "show uses the series delete confirmation for recurring events and event title for single events" do
        get tool_calendar_event_path(@tool, @meeting)
        assert_select "a[data-turbo-confirm=?]", "Delete “#{@meeting.summary}”?"

        standup = calendars_calendars(:personal).events.create!(
          uid: "standup-confirm@dobase",
          summary: "Standup",
          starts_at: Time.utc(2030, 1, 7, 9, 30),
          ends_at: Time.utc(2030, 1, 7, 9, 45),
          recurrence_frequency: "weekly",
          recurrence_end_type: "never"
        )

        get tool_calendar_event_path(@tool, standup)
        assert_select "a[data-turbo-confirm=?]", "Delete every time “Standup” repeats?"
      end

      test "show and edit for a single occurrence offer this event or all events and persist only that occurrence" do
        standup = calendars_calendars(:personal).events.create!(
          uid: "standup-occ@dobase",
          summary: "Standup",
          starts_at: Time.utc(2030, 1, 7, 9, 30),
          ends_at: Time.utc(2030, 1, 7, 9, 45),
          recurrence_frequency: "weekly",
          recurrence_days_of_week: [ "MO" ],
          recurrence_end_type: "never"
        )
        occurrence = "2030-01-14T09:30:00Z"

        get tool_calendar_event_path(@tool, standup, occurrence: occurrence)
        assert_response :success
        assert_select "[role=menu] a", text: "This event"
        assert_select "[role=menu] a", text: "All events"

        get edit_tool_calendar_event_path(@tool, standup, occurrence: occurrence)
        assert_response :success
        assert_select "input[type=hidden][name=occurrence][value=?]:not([id])", occurrence
        assert_select "select[name='calendars_event[recurrence_frequency]']", count: 0
        assert_select "a", text: "Edit all events"

        patch tool_calendar_event_path(@tool, standup), params: {
          occurrence: occurrence,
          calendars_event: { summary: "Standup (moved)", start_time: "2030-01-15T11:00", end_time: "2030-01-15T11:30", location: "Room B" }
        }
        assert_redirected_to tool_calendar_path(@tool, week_start: "2030-01-14")
        assert_enqueued_with job: PushEventJob, args: [ standup.id, :update ]
        assert_equal "Standup", standup.reload.summary
        assert_equal 1, standup.active_recurrence_overrides.size
        assert_equal "Standup (moved)", standup.active_recurrence_overrides.first["summary"]
      end

      test "deleting a single occurrence skips only that occurrence and pushes an update" do
        standup = calendars_calendars(:personal).events.create!(
          uid: "standup-del@dobase",
          summary: "Standup",
          starts_at: Time.utc(2030, 1, 7, 9, 30),
          ends_at: Time.utc(2030, 1, 7, 9, 45),
          recurrence_frequency: "weekly",
          recurrence_days_of_week: [ "MO" ],
          recurrence_end_type: "never"
        )
        occurrence = "2030-01-14T09:30:00Z"

        assert_no_difference -> { ::Calendars::Event.count } do
          delete tool_calendar_event_path(@tool, standup, occurrence: occurrence),
            headers: { "Referer" => tool_calendar_url(@tool, week_start: "2030-01-14") }
        end

        assert_redirected_to tool_calendar_path(@tool, week_start: "2030-01-14")
        assert_enqueued_with job: PushEventJob, args: [ standup.id, :update ]
        assert_no_enqueued_jobs only: DeleteCalendarEventJob
        assert_equal [ occurrence ], standup.reload.excluded_recurrence_ids
      end

      test "a change from a rolling phone view keeps the start parameter" do
        viewed = { "Referer" => tool_calendar_url(@tool, start: "2030-01-13") }
        trip = calendars_calendars(:personal).events.create!(uid: "rolling-trip@dobase", summary: "Trip",
          starts_at: Time.utc(2030, 1, 14, 9), ends_at: Time.utc(2030, 1, 14, 17))

        patch tool_calendar_event_path(@tool, trip), params: { calendars_event: { summary: "Renamed" } }, headers: viewed
        assert_redirected_to tool_calendar_path(@tool, start: "2030-01-13")

        patch tool_calendar_event_path(@tool, trip), params: {
          calendars_event: { start_time: "2030-02-01T09:00", end_time: "2030-02-01T17:00" }
        }, headers: viewed
        assert_redirected_to tool_calendar_path(@tool, start: "2030-02-01")
      end

      private

      # The fixtures' meeting is tomorrow, which on a Sunday is next week
      def calendar_path_showing(event)
        monday = event.first_day.beginning_of_week(:monday)
        tool_calendar_path(@tool, week_start: (monday unless monday == Date.current.beginning_of_week(:monday)))
      end
    end
  end
end
