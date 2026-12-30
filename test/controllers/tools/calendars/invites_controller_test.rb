# frozen_string_literal: true

require "test_helper"

module Tools
  module Calendars
    class InvitesControllerTest < ActionDispatch::IntegrationTest
      setup do
        sign_in_as users(:one)
        @calendar_tool = tools(:my_calendar)
        @own_invite = invite_for(mails_messages(:inbox_unread), summary: "Planning session")
        @foreign_invite = invite_for(mails_messages(:other_inbox), summary: "Board meeting")
      end

      test "accepting an invite from your own mail adds it to the calendar with its attendees" do
        attendees = [
          { "email" => "alice@example.com", "name" => "Alice", "status" => "accepted", "role" => "req-participant", "rsvp" => false },
          { "email" => "one@example.com", "name" => "User One", "status" => "needs-action", "role" => "req-participant", "rsvp" => true }
        ]
        @own_invite.update!(attendees_json: attendees.to_json)
        calendar = calendars_calendars(:personal)

        email_url = tool_mail_url(tools(:my_mail), mails_messages(:inbox_unread))

        assert_difference -> { calendar.events.count }, 1 do
          post tool_calendar_invites_path(@calendar_tool), params: { invite_id: @own_invite.id, calendar_id: calendar.id },
                                                           headers: { "HTTP_REFERER" => email_url }
        end

        assert_redirected_to email_url
        event = calendar.events.find_by!(uid: @own_invite.uid)
        assert_equal [ "Planning session", attendees ], [ event.summary, event.attendees ]
        @own_invite.reload
        assert_equal [ "accepted", calendar, event ], [ @own_invite.status, @own_invite.added_to_calendar, @own_invite.created_event ]
        assert_enqueued_with job: PushEventJob, args: [ event.id, :create ]
      end

      test "accepting an all-day invite west of UTC adds an all-day event on the same dates" do
        users(:one).update!(timezone: "Pacific Time (US & Canada)")
        @own_invite.update!(all_day: true, starts_at: Time.utc(2030, 1, 10), ends_at: Time.utc(2030, 1, 12))
        calendar = calendars_calendars(:personal)

        post tool_calendar_invites_path(@calendar_tool), params: { invite_id: @own_invite.id, calendar_id: calendar.id }

        event = calendar.events.find_by!(uid: @own_invite.uid)
        assert event.all_day?
        assert_equal [ Time.utc(2030, 1, 10), Time.utc(2030, 1, 12) ], [ event.starts_at, event.ends_at ]
        Time.use_zone("America/Los_Angeles") do
          assert_equal [ Date.new(2030, 1, 10), Date.new(2030, 1, 11) ], [ event.first_day, event.last_day ]
        end
      end

      test "accepting an invitation to a series adds the whole series, with its skipped and moved occurrences" do
        ics = <<~ICS
          BEGIN:VCALENDAR
          METHOD:REQUEST
          PRODID:Microsoft Exchange Server 2010
          VERSION:2.0
          BEGIN:VTIMEZONE
          TZID:W. Europe Standard Time
          BEGIN:STANDARD
          DTSTART:16010101T030000
          TZOFFSETFROM:+0200
          TZOFFSETTO:+0100
          RRULE:FREQ=YEARLY;INTERVAL=1;BYDAY=-1SU;BYMONTH=10
          END:STANDARD
          BEGIN:DAYLIGHT
          DTSTART:16010101T020000
          TZOFFSETFROM:+0100
          TZOFFSETTO:+0200
          RRULE:FREQ=YEARLY;INTERVAL=1;BYDAY=-1SU;BYMONTH=3
          END:DAYLIGHT
          END:VTIMEZONE
          BEGIN:VEVENT
          UID:weekly-sync@example.com
          DTSTART;TZID=W. Europe Standard Time:20301007T100000
          DTEND;TZID=W. Europe Standard Time:20301007T103000
          RRULE:FREQ=WEEKLY;COUNT=5
          EXDATE;TZID=W. Europe Standard Time:20301014T100000
          SUMMARY:Weekly sync
          END:VEVENT
          BEGIN:VEVENT
          UID:weekly-sync@example.com
          RECURRENCE-ID;TZID=W. Europe Standard Time:20301021T100000
          DTSTART;TZID=W. Europe Standard Time:20301021T140000
          DTEND;TZID=W. Europe Standard Time:20301021T143000
          SUMMARY:Weekly sync (afternoon)
          END:VEVENT
          END:VCALENDAR
        ICS
        users(:one).update!(timezone: "Eastern Time (US & Canada)")
        invite = mails_messages(:inbox_unread).calendar_invites.create!(uid: "weekly-sync@example.com", method: "REQUEST", summary: "Weekly sync", status: "pending",
          starts_at: Time.utc(2030, 10, 7, 8), ends_at: Time.utc(2030, 10, 7, 8, 30), raw_icalendar: ics)
        calendar = calendars_calendars(:personal)

        post tool_calendar_invites_path(@calendar_tool), params: { invite_id: invite.id, calendar_id: calendar.id }

        event = calendar.events.find_by!(uid: "weekly-sync@example.com")
        assert event.is_recurring?
        assert_equal "FREQ=WEEKLY;COUNT=5", event.rrule
        # 10:00 in Amsterdam, before and after the clocks go back on October 27th; the 14th is skipped, the 21st moved
        assert_equal [ Time.utc(2030, 10, 7, 8), Time.utc(2030, 10, 28, 9), Time.utc(2030, 11, 4, 9) ],
          IceCube::Schedule.from_yaml(event.recurrence_schedule).all_occurrences.map(&:utc)
        assert_equal [ [ Time.utc(2030, 10, 21, 12), "Weekly sync (afternoon)" ] ],
          event.recurrence_overrides.map { |override| [ Time.iso8601(override["starts_at"]).utc, override["summary"] ] }

        get tool_calendar_path(@calendar_tool, format: :json), params: { start_date: "2030-10-01", end_date: "2030-11-10" }
        starts = response.parsed_body["events"].select { |listed| listed["uid"] == "weekly-sync@example.com" }.map { |listed| Time.iso8601(listed["starts_at"]).utc }
        assert_equal [ Time.utc(2030, 10, 7, 8), Time.utc(2030, 10, 21, 12), Time.utc(2030, 10, 28, 9), Time.utc(2030, 11, 4, 9) ], starts
      end

      test "accepting an invite the calendar server already added uses the server's event instead of adding another" do
        calendar = calendars_calendars(:personal)
        synced = calendar.events.create!(uid: @own_invite.uid, summary: "Planning session (room 4)", starts_at: 2.days.from_now, ends_at: 2.days.from_now + 1.hour,
          etag: "from-server", remote_href: "#{calendar.remote_url}planning.ics")

        assert_no_difference -> { ::Calendars::Event.count } do
          post tool_calendar_invites_path(@calendar_tool), params: { invite_id: @own_invite.id, calendar_id: calendar.id }
        end

        assert_equal [ "accepted", calendar, synced ], [ @own_invite.reload.status, @own_invite.added_to_calendar, @own_invite.created_event ]
        assert_equal [ "Planning session (room 4)", "from-server" ], [ synced.reload.summary, synced.etag ]
        assert_no_enqueued_jobs only: PushEventJob
      end

      test "accepting a newer invitation for an event added from an earlier one moves that event" do
        calendar = calendars_calendars(:personal)
        post tool_calendar_invites_path(@calendar_tool), params: { invite_id: @own_invite.id, calendar_id: calendar.id }
        event = calendar.events.find_by!(uid: @own_invite.uid)
        event.update!(etag: "pushed", remote_href: "#{calendar.remote_url}#{event.uid}.ics")
        moved = mails_messages(:inbox_read).calendar_invites.create!(uid: @own_invite.uid, method: "REQUEST", summary: "Planning session (moved)", status: "pending",
          starts_at: Time.utc(2031, 3, 4, 13), ends_at: Time.utc(2031, 3, 4, 14))

        assert_no_difference -> { ::Calendars::Event.count } do
          post tool_calendar_invites_path(@calendar_tool), params: { invite_id: moved.id, calendar_id: calendar.id }
        end

        assert_equal [ "Planning session (moved)", Time.utc(2031, 3, 4, 13) ], [ event.reload.summary, event.starts_at ]
        assert_equal [ "accepted", event ], [ moved.reload.status, moved.created_event ]
        assert_enqueued_with job: PushEventJob, args: [ event.id, :update ]
      end

      test "accepting an invitation for one occurrence moves that occurrence and leaves the series" do
        calendar = calendars_calendars(:personal)
        accept detect(:inbox_unread, series_ics), calendar
        event = calendar.events.find_by!(uid: "weekly@example.com")
        event.update!(etag: "pushed", remote_href: "#{calendar.remote_url}weekly.ics")
        moved = detect(:inbox_read, occurrence_ics("20301021", "20301021T120000Z", "20301021T123000Z"))

        assert_no_difference(-> { ::Calendars::Event.count }) { accept moved, calendar }

        event.reload
        assert_equal [ true, "FREQ=WEEKLY;COUNT=5", Time.utc(2030, 10, 7, 8) ], [ event.is_recurring?, event.rrule, event.starts_at ]
        assert_equal [ Time.utc(2030, 10, 21, 12), "Weekly sync (moved)" ],
          event.occurrence_at(Time.utc(2030, 10, 21, 8)).then { |occurrence| [ occurrence.starts_at, occurrence.summary ] }
        assert_equal Time.utc(2030, 10, 14, 8), event.occurrence_at(Time.utc(2030, 10, 14, 8)).starts_at
        assert_equal [ "accepted", event ], [ moved.reload.status, moved.created_event ]
        assert_enqueued_with job: PushEventJob, args: [ event.id, :update ]

        sent = IcalendarFile.parse(Caldav::EventIcalendar.new(event).to_ical).first.events
        assert_equal [ "FREQ=WEEKLY;COUNT=5", nil ], sent.map { |component| component.rrule.first&.value_ical }
        assert_equal Time.utc(2030, 10, 21, 8), sent.last.recurrence_id.to_time
      end

      test "accepting an invitation for an occurrence the series doesn't have changes nothing" do
        calendar = calendars_calendars(:personal)
        accept detect(:inbox_unread, series_ics), calendar
        event = calendar.events.find_by!(uid: "weekly@example.com")
        moved = detect(:inbox_read, occurrence_ics("20301022", "20301022T120000Z", "20301022T123000Z"))

        assert_no_changes(-> { event.reload.attributes }) { accept moved, calendar }

        assert_match "Occurrence not found", flash[:alert]
        assert_equal "pending", moved.reload.status
      end

      test "accepting an invitation for one occurrence of a series that isn't here adds it by itself" do
        calendar = calendars_calendars(:personal)
        accept detect(:inbox_read, occurrence_ics("20301021", "20301021T120000Z", "20301021T123000Z")), calendar

        event = calendar.events.find_by!(uid: "weekly@example.com")
        assert_equal [ false, Time.utc(2030, 10, 21, 12) ], [ event.is_recurring?, event.starts_at ]
      end

      test "an older invitation doesn't undo a newer one" do
        calendar = calendars_calendars(:personal)
        # An update counts up its SEQUENCE; one that doesn't is still written later (DTSTAMP)
        [ [ 1, "20300901T100000Z" ], [ 0, "20300902T100000Z" ] ].each_with_index do |(sequence, stamp), index|
          uid = "review-#{index}@example.com"
          older = detect(:inbox_unread, single_ics(uid, "20301007", sequence: 0, stamp: "20300901T100000Z"))
          accept detect(:inbox_read, single_ics(uid, "20301009", sequence: sequence, stamp: stamp)), calendar
          event = calendar.events.find_by!(uid: uid)

          assert_no_enqueued_jobs(only: PushEventJob) { accept older, calendar }

          assert_equal "This invitation is no longer valid.", flash[:alert]
          assert_equal [ Time.utc(2030, 10, 9, 8), "pending" ], [ event.reload.starts_at, older.reload.status ]
        end
      end

      test "an older invitation for another occurrence still counts" do
        calendar = calendars_calendars(:personal)
        accept detect(:inbox_unread, series_ics), calendar
        accept detect(:inbox_read, occurrence_ics("20301021", "20301021T120000Z", "20301021T123000Z", sequence: 3)), calendar
        accept detect(:starred_message, occurrence_ics("20301028", "20301028T120000Z", "20301028T123000Z", sequence: 1)), calendar

        event = calendar.events.find_by!(uid: "weekly@example.com")
        assert_equal [ Time.utc(2030, 10, 21, 12), Time.utc(2030, 10, 28, 12) ],
          event.recurrence_overrides.map { |override| Time.iso8601(override["starts_at"]).utc }
      end

      test "an invitation for the series leaves an occurrence that was moved by itself where it is" do
        calendar = calendars_calendars(:personal)
        moved = occurrence_ics("20301021", "20301021T120000Z", "20301021T123000Z", sequence: 2)
        # Older than the moved occurrence, and newer with nothing about when it is
        [ { sequence: 1, stamp: "20300903T100000Z" }, { sequence: 3, stamp: "20300904T100000Z" } ].each do |update|
          ::Calendars::Invite.where(uid: "weekly@example.com").delete_all
          calendar.events.where(uid: "weekly@example.com").destroy_all
          accept detect(:inbox_unread, series_ics), calendar
          accept detect(:inbox_read, moved), calendar
          accept detect(:starred_message, series_ics(summary: "Renamed", **update)), calendar

          event = calendar.events.find_by!(uid: "weekly@example.com")
          assert_equal [ "Renamed", Time.utc(2030, 10, 21, 12) ], [ event.summary, event.occurrence_at(Time.utc(2030, 10, 21, 8)).starts_at ]
          sent = IcalendarFile.parse(Caldav::EventIcalendar.new(event).to_ical).first.events
          assert_equal [ Time.utc(2030, 10, 21, 8) ], sent.filter_map { |component| component.recurrence_id&.to_time&.utc }
        end
      end

      test "a series that was added after one of its occurrences keeps that one moved" do
        calendar = calendars_calendars(:personal)
        accept detect(:inbox_read, occurrence_ics("20301021", "20301021T120000Z", "20301021T123000Z")), calendar
        accept detect(:inbox_unread, series_ics), calendar

        event = calendar.events.find_by!(uid: "weekly@example.com")
        assert_equal Time.utc(2030, 10, 21, 12), event.occurrence_at(Time.utc(2030, 10, 21, 8)).starts_at
      end

      test "an occurrence goes by what the newest invitation says, also when that is the one for the series" do
        calendar = calendars_calendars(:personal)
        accept detect(:inbox_unread, series_ics), calendar
        older = detect(:inbox_read, occurrence_ics("20301021", "20301021T120000Z", "20301021T123000Z"))
        accept detect(:starred_message, series_ics("END:VEVENT", "BEGIN:VEVENT", "UID:weekly@example.com", "DTSTAMP:20300905T100000Z",
          "RECURRENCE-ID:20301021T080000Z", "DTSTART:20301021T150000Z", "DTEND:20301021T153000Z", "SEQUENCE:2", "SUMMARY:Weekly sync",
          sequence: 2, stamp: "20300905T100000Z")), calendar

        accept older, calendar

        assert_equal "This invitation is no longer valid.", flash[:alert]
        event = calendar.events.find_by!(uid: "weekly@example.com")
        assert_equal Time.utc(2030, 10, 21, 15), event.occurrence_at(Time.utc(2030, 10, 21, 8)).starts_at
      end

      test "without a calendar named, an invitation goes to one that takes events" do
        calendars_calendars(:personal).update!(is_default: true, enabled: false)

        post tool_calendar_invites_path(@calendar_tool), params: { invite_id: @own_invite.id }

        assert_equal [ "accepted", calendars_calendars(:work) ], [ @own_invite.reload.status, @own_invite.added_to_calendar ]
      end

      test "accepting an invite without a title adds an untitled event" do
        @own_invite.update!(summary: nil)
        calendar = calendars_calendars(:personal)

        post tool_calendar_invites_path(@calendar_tool), params: { invite_id: @own_invite.id, calendar_id: calendar.id }

        assert_equal "(No title)", calendar.events.find_by!(uid: @own_invite.uid).summary
        assert_equal "accepted", @own_invite.reload.status
      end

      test "cannot accept an invite from mail the user has no access to" do
        assert_no_difference -> { ::Calendars::Event.count } do
          post tool_calendar_invites_path(@calendar_tool),
               params: { invite_id: @foreign_invite.id, calendar_id: calendars_calendars(:personal).id }
        end

        assert_redirected_to root_path
        assert_equal "pending", @foreign_invite.reload.status
        assert_not ::Calendars::Event.exists?(summary: "Board meeting")
      end

      test "declining an invite from your own mail" do
        delete tool_calendar_invite_path(@calendar_tool, @own_invite)

        assert_equal "declined", @own_invite.reload.status
      end

      test "cannot decline an invite from mail the user has no access to" do
        delete tool_calendar_invite_path(@calendar_tool, @foreign_invite)

        assert_redirected_to root_path
        assert_equal "pending", @foreign_invite.reload.status
      end

      test "an invitation added from the workspace goes back to its mail, which is another tool's" do
        post tool_calendar_invites_path(@calendar_tool), params: { invite_id: @own_invite.id, calendar_id: calendars_calendars(:personal).id },
          headers: { "HTTP_REFERER" => workspace_url, "X-Tile" => "1", "X-Tile-Address" => tool_mail_path(tools(:my_mail), mails_messages(:inbox_unread)) }

        assert_redirected_to tool_mail_url(tools(:my_mail), mails_messages(:inbox_unread))
        assert_match(/\AAdded to Personal: \w{3} \d+ \w{3}( \d{4})?, \d\d:\d\d\.\z/, flash[:notice])
        assert flash[:undo].present?
      end

      test "undoing an invitation that was added takes the event it made out of the calendar" do
        calendar = calendars_calendars(:personal)
        post tool_calendar_invites_path(@calendar_tool), params: { invite_id: @own_invite.id, calendar_id: calendar.id }
        event = @own_invite.reload.created_event
        undo = flash[:undo]

        assert_difference -> { calendar.events.count }, -1 do
          delete undo["url"], params: undo["params"]
        end

        assert_redirected_to tool_mail_url(tools(:my_mail), mails_messages(:inbox_unread))
        assert_equal "Taken out of the calendar again.", flash[:notice]
        assert_equal [ "pending", nil, nil ], [ @own_invite.reload.status, @own_invite.added_to_calendar, @own_invite.created_event ]
        assert_not ::Calendars::Event.exists?(event.id)
        assert_enqueued_with job: DeleteCalendarEventJob
      end

      test "undoing leaves an event that was in the calendar before the invitation" do
        calendar = calendars_calendars(:personal)
        server_copy = calendar.events.create!(uid: @own_invite.uid, summary: "Planning session", starts_at: @own_invite.starts_at, ends_at: @own_invite.ends_at)
        post tool_calendar_invites_path(@calendar_tool), params: { invite_id: @own_invite.id, calendar_id: calendar.id }
        undo = flash[:undo]

        delete undo["url"], params: undo["params"]

        assert_equal "The invitation is open again.", flash[:notice]
        assert ::Calendars::Event.exists?(server_copy.id)
        assert_equal "pending", @own_invite.reload.status
      end

      test "an undo is someone's own, and only for the adding it was made for" do
        post tool_calendar_invites_path(@calendar_tool), params: { invite_id: @own_invite.id, calendar_id: calendars_calendars(:personal).id }
        undo = flash[:undo]

        delete undo["url"], params: { token: "forged" }
        assert_equal "That can't be undone any more.", flash[:alert]
        assert_equal "accepted", @own_invite.reload.status

        # Declined since: that stays
        @own_invite.update!(status: "declined")
        delete undo["url"], params: undo["params"]
        assert_equal "declined", @own_invite.reload.status
      end

      test "someone no longer on the calendar can't undo into it by way of another calendar" do
        post tool_calendar_invites_path(@calendar_tool), params: { invite_id: @own_invite.id, calendar_id: calendars_calendars(:personal).id }
        event, undo = @own_invite.reload.created_event, flash[:undo]
        @calendar_tool.collaborators.where(user: users(:one)).delete_all

        tools(:other_calendar).collaborators.create!(user: users(:one), role: "collaborator")

        delete tool_calendar_invite_acceptance_path(tools(:other_calendar), @own_invite), params: undo["params"]

        assert_equal "That can't be undone any more.", flash[:alert]
        assert ::Calendars::Event.exists?(event.id)
        assert_equal "accepted", @own_invite.reload.status
      end

      test "refuses non-REQUEST or cancelled invites without creating events or pushing to CalDAV" do
        calendar = calendars_calendars(:personal)
        reply = invite_for(mails_messages(:inbox_unread), summary: "Reply", method: "REPLY")
        cancel = invite_for(mails_messages(:inbox_unread), summary: "Cancelled", method: "CANCEL", status: "cancelled")
        publish = invite_for(mails_messages(:inbox_unread), summary: "Published", method: "PUBLISH")
        cancelled_request = invite_for(mails_messages(:inbox_unread), summary: "Was cancelled", method: "REQUEST", status: "cancelled")

        [ reply, cancel, publish, cancelled_request ].each do |invite|
          assert_no_difference -> { ::Calendars::Event.count } do
            assert_no_enqueued_jobs only: PushEventJob do
              post tool_calendar_invites_path(@calendar_tool), params: { invite_id: invite.id, calendar_id: calendar.id }
            end
          end
          assert_redirected_to tool_mail_url(tools(:my_mail), mails_messages(:inbox_unread))
          assert flash[:alert].present?
          assert_nil invite.reload.created_event_id
        end
      end

      private

      def accept(invite, calendar)
        post tool_calendar_invites_path(@calendar_tool), params: { invite_id: invite.id, calendar_id: calendar.id }
      end

      def detect(message, ics)
        MailInviteDetectorService.new(mails_messages(message), calendar_data: ics).detect_and_create_invite
      end

      def request_ics(*lines)
        [ "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Test//Test//EN", "METHOD:REQUEST", "BEGIN:VEVENT", *lines, "END:VEVENT", "END:VCALENDAR", "" ].join("\r\n")
      end

      def series_ics(*more, sequence: 0, stamp: "20300901T100000Z", summary: "Weekly sync")
        request_ics("UID:weekly@example.com", "DTSTAMP:#{stamp}", "DTSTART:20301007T080000Z", "DTEND:20301007T083000Z",
          "RRULE:FREQ=WEEKLY;COUNT=5", "SEQUENCE:#{sequence}", "SUMMARY:#{summary}", *more)
      end

      def occurrence_ics(day, starts_at, ends_at, sequence: 1)
        request_ics("UID:weekly@example.com", "DTSTAMP:20300902T100000Z", "RECURRENCE-ID:#{day}T080000Z", "DTSTART:#{starts_at}", "DTEND:#{ends_at}",
          "SEQUENCE:#{sequence}", "SUMMARY:Weekly sync (moved)")
      end

      def single_ics(uid, day, sequence:, stamp:)
        request_ics("UID:#{uid}", "DTSTAMP:#{stamp}", "DTSTART:#{day}T080000Z", "DTEND:#{day}T083000Z", "SEQUENCE:#{sequence}", "SUMMARY:Review")
      end

      def invite_for(message, summary:, method: "REQUEST", status: "pending")
        message.calendar_invites.create!(
          uid: "#{SecureRandom.uuid}@example.com",
          method: method,
          summary: summary,
          starts_at: 2.days.from_now,
          ends_at: 2.days.from_now + 1.hour,
          status: status
        )
      end
    end
  end
end
