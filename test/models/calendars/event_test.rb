# frozen_string_literal: true

require "test_helper"

module Calendars
  class EventTest < ActiveSupport::TestCase
    test "belongs to a calendar" do
      event = calendars_events(:meeting)
      assert_equal calendars_calendars(:personal), event.calendar
    end

    test "has one account through calendar" do
      event = calendars_events(:meeting)
      assert_equal calendars_accounts(:icloud_account), event.account
    end

    test "validates uid presence" do
      event = build_event(uid: nil)
      assert_not event.valid?
      assert_includes event.errors[:uid], "can't be blank"
    end

    test "validates summary presence" do
      event = build_event(summary: nil)
      assert_not event.valid?
      assert_includes event.errors[:summary], "can't be blank"
    end

    test "validates starts_at presence" do
      event = build_event(starts_at: nil)
      assert_not event.valid?
      assert_includes event.errors[:starts_at], "can't be blank"
    end

    test "validates ends_at presence" do
      event = build_event(ends_at: nil)
      assert_not event.valid?
      assert_includes event.errors[:ends_at], "can't be blank"
    end

    test "validates ends_at is after starts_at" do
      event = build_event(
        starts_at: 1.hour.from_now,
        ends_at: 1.hour.ago
      )
      assert_not event.valid?
      assert_includes event.errors.full_messages, "End must be after the start"
    end

    test "allows ends_at equal to starts_at" do
      time = 1.hour.from_now
      event = build_event(starts_at: time, ends_at: time)
      assert event.valid?
    end

    test "validates status inclusion" do
      event = calendars_events(:meeting)

      %w[tentative confirmed cancelled].each do |status|
        event.status = status
        assert event.valid?, "Expected #{status} to be valid"
      end

      event.status = nil
      assert event.valid?, "Expected nil status to be valid"

      event.status = "invalid"
      assert_not event.valid?
    end

    test "start_time alias returns starts_at" do
      event = calendars_events(:meeting)
      assert_equal event.starts_at, event.start_time
    end

    test "end_time alias returns ends_at" do
      event = calendars_events(:meeting)
      assert_equal event.ends_at, event.end_time
    end

    test "in_range scope returns events overlapping date range" do
      calendar = calendars_calendars(:personal)

      # Create events with known times
      past_event = Calendars::Event.create!(
        calendar: calendar,
        uid: "past-event",
        summary: "Past Event",
        starts_at: 2.days.ago,
        ends_at: 1.day.ago
      )

      current_event = Calendars::Event.create!(
        calendar: calendar,
        uid: "current-event",
        summary: "Current Event",
        starts_at: 1.hour.ago,
        ends_at: 1.hour.from_now
      )

      future_event = Calendars::Event.create!(
        calendar: calendar,
        uid: "future-event",
        summary: "Future Event",
        starts_at: 2.days.from_now,
        ends_at: 3.days.from_now
      )

      # Query for events today
      today_start = Time.current.beginning_of_day
      today_end = Time.current.end_of_day

      results = Calendars::Event.in_range(today_start, today_end)

      assert_includes results, current_event
      assert_not_includes results, past_event
      assert_not_includes results, future_event
    end

    test "recurring scope returns recurring events" do
      calendar = calendars_calendars(:personal)

      recurring = Calendars::Event.create!(
        calendar: calendar,
        uid: "recurring-event",
        summary: "Weekly Meeting",
        starts_at: 1.hour.from_now,
        ends_at: 2.hours.from_now,
        is_recurring: true,
        rrule: "FREQ=WEEKLY;BYDAY=MO"
      )

      non_recurring = calendars_events(:meeting)

      results = Calendars::Event.recurring

      assert_includes results, recurring
      assert_not_includes results, non_recurring
    end

    test "non_recurring scope returns non-recurring events" do
      calendar = calendars_calendars(:personal)

      recurring = Calendars::Event.create!(
        calendar: calendar,
        uid: "recurring-event-2",
        summary: "Weekly Meeting",
        starts_at: 1.hour.from_now,
        ends_at: 2.hours.from_now,
        is_recurring: true
      )

      non_recurring = calendars_events(:meeting)

      results = Calendars::Event.non_recurring

      assert_includes results, non_recurring
      assert_not_includes results, recurring
    end

    test "by_start scope orders by starts_at ascending" do
      calendar = calendars_calendars(:personal)

      # Clear existing events
      calendar.events.destroy_all

      later = Calendars::Event.create!(
        calendar: calendar,
        uid: "later-event",
        summary: "Later",
        starts_at: 2.hours.from_now,
        ends_at: 3.hours.from_now
      )

      earlier = Calendars::Event.create!(
        calendar: calendar,
        uid: "earlier-event",
        summary: "Earlier",
        starts_at: 1.hour.from_now,
        ends_at: 2.hours.from_now
      )

      results = calendar.events.by_start
      assert_equal earlier, results.first
      assert_equal later, results.second
    end

    test "attendees returns empty array for blank json" do
      event = calendars_events(:meeting)
      event.attendees_json = nil
      assert_equal [], event.attendees
    end

    test "attendees returns parsed json" do
      event = calendars_events(:meeting)
      attendees_data = [
        { "email" => "alice@example.com", "name" => "Alice", "status" => "accepted" },
        { "email" => "bob@example.com", "name" => "Bob", "status" => "tentative" }
      ]
      event.attendees = attendees_data

      assert_equal attendees_data, event.attendees
    end

    test "attendees handles invalid json gracefully" do
      event = calendars_events(:meeting)
      event.attendees_json = "not valid json"
      assert_equal [], event.attendees
    end

    test "duration_minutes calculates correctly" do
      event = calendars_events(:meeting)
      event.starts_at = Time.current
      event.ends_at = 90.minutes.from_now

      assert_equal 90, event.duration_minutes
    end

    test "duration_hours calculates correctly" do
      event = calendars_events(:meeting)
      event.starts_at = Time.current
      event.ends_at = 90.minutes.from_now

      assert_equal 1.5, event.duration_hours
    end

    test "multi_day? returns true for events spanning multiple days" do
      event = calendars_events(:multi_day_event)
      assert event.multi_day?
    end

    test "multi_day? returns false for same-day events" do
      event = calendars_events(:meeting)
      assert_not event.multi_day?
    end

    test "all_day event" do
      event = calendars_events(:all_day_event)
      assert event.all_day?
    end

    # -- All-day events --

    test "an all-day event keeps the dates it was made with, west and east of UTC" do
      [ "Eastern Time (US & Canada)", "Amsterdam" ].each do |zone|
        event = Time.use_zone(zone) do
          build_event(all_day: true, start_time: "2030-01-10 00:00", end_time: "2030-01-11 23:59:59").tap(&:save!)
        end

        assert_equal [ Time.utc(2030, 1, 10), Time.utc(2030, 1, 12) ], [ event.starts_at, event.ends_at ], zone
        Time.use_zone("Tokyo") { assert_equal [ Date.new(2030, 1, 10), Date.new(2030, 1, 11) ], [ event.first_day, event.last_day ], zone }
      end
    end

    test "an all-day event takes midnight UTC as a date, and an end at midnight as the end of the day before" do
      Time.use_zone("Eastern Time (US & Canada)") do
        synced = build_event(all_day: true, starts_at: Time.utc(2030, 1, 10), ends_at: Time.utc(2030, 1, 11))
        made_here = build_event(all_day: true, start_time: "2030-01-10 00:00", end_time: "2030-01-11 00:00")
        from_a_form = build_event(all_day: true, start_time: "2030-01-10 15:00", end_time: "2030-01-10 16:00")

        [ synced, made_here, from_a_form ].each do |event|
          assert event.valid?
          assert_equal [ Date.new(2030, 1, 10), Date.new(2030, 1, 10) ], [ event.first_day, event.last_day ]
        end
      end
    end

    test "an all-day event can't end before it starts" do
      event = Time.use_zone("Amsterdam") { build_event(all_day: true, start_time: "2030-01-11 00:00", end_time: "2030-01-10 00:00") }

      assert_not event.valid?
      assert_includes event.errors[:ends_at], "must be after the start"
    end

    test "a repeating all-day event stays on its dates after a change to summer time" do
      event = Time.use_zone("Amsterdam") do
        build_event(all_day: true, start_time: "2030-01-10 00:00", end_time: "2030-01-10 23:59",
          recurrence_frequency: "monthly", recurrence_end_type: "until", recurrence_until: "2030-07-10").tap(&:save!)
      end

      assert_equal "FREQ=MONTHLY;BYMONTHDAY=10;UNTIL=20300710T235959Z", event.rrule
      occurrences = IceCube::Schedule.from_yaml(event.recurrence_schedule).all_occurrences
      assert_equal (1..7).map { |month| Time.utc(2030, month, 10) }, occurrences
    end

    test "during finds timed events by the days in the time zone and all-day events by their dates" do
      calendar = calendars_calendars(:work)
      Time.use_zone("Eastern Time (US & Canada)") do
        on_the_day = build_event(calendar: calendar, all_day: true, start_time: "2030-01-10", end_time: "2030-01-10 23:59").tap(&:save!)
        build_event(calendar: calendar, all_day: true, start_time: "2030-01-09", end_time: "2030-01-09 23:59").save!
        build_event(calendar: calendar, all_day: true, start_time: "2030-01-11", end_time: "2030-01-11 23:59").save!
        late = build_event(calendar: calendar, start_time: "2030-01-10 23:00", end_time: "2030-01-10 23:30").tap(&:save!)
        build_event(calendar: calendar, start_time: "2030-01-11 00:30", end_time: "2030-01-11 01:00").save!

        assert_equal [ on_the_day, late ], calendar.events.during(Date.new(2030, 1, 10), Date.new(2030, 1, 10)).by_start
      end
    end

    # -- Recurrence: building from form --

    test "builds daily recurrence from form" do
      event = build_event(recurrence_frequency: "daily", recurrence_interval: 1, recurrence_end_type: "never")
      assert event.valid?
      assert event.is_recurring?
      assert_equal "FREQ=DAILY", event.rrule
      assert event.recurrence_schedule.present?
    end

    test "builds daily recurrence with interval" do
      event = build_event(recurrence_frequency: "daily", recurrence_interval: 3, recurrence_end_type: "never")
      assert event.valid?
      assert_equal "FREQ=DAILY;INTERVAL=3", event.rrule
    end

    test "builds weekly recurrence with days" do
      event = build_event(
        recurrence_frequency: "weekly",
        recurrence_interval: 2,
        recurrence_days_of_week: [ "MO", "WE", "FR" ],
        recurrence_end_type: "never"
      )
      assert event.valid?
      assert_equal "FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,WE,FR", event.rrule
    end

    test "builds monthly recurrence by day of month" do
      event = build_event(
        starts_at: Time.zone.local(2026, 2, 15, 10, 0),
        ends_at: Time.zone.local(2026, 2, 15, 11, 0),
        recurrence_frequency: "monthly",
        recurrence_interval: 1,
        recurrence_monthly_by: "day_of_month",
        recurrence_end_type: "count",
        recurrence_count: 12
      )
      assert event.valid?
      assert_match(/FREQ=MONTHLY/, event.rrule)
      assert_match(/BYMONTHDAY=15/, event.rrule)
      assert_match(/COUNT=12/, event.rrule)
    end

    test "builds monthly recurrence by day of week" do
      # Feb 16 2026 is a Monday, 3rd week
      event = build_event(
        starts_at: Time.zone.local(2026, 2, 16, 10, 0),
        ends_at: Time.zone.local(2026, 2, 16, 11, 0),
        recurrence_frequency: "monthly",
        recurrence_interval: 1,
        recurrence_monthly_by: "day_of_week",
        recurrence_end_type: "never"
      )
      assert event.valid?
      assert_match(/BYDAY=3MO/, event.rrule)
    end

    test "monthly recurrence without a repeat-by choice repeats on the day of the month" do
      event = build_event(
        starts_at: Time.zone.local(2026, 2, 16, 10, 0),
        ends_at: Time.zone.local(2026, 2, 16, 11, 0),
        recurrence_frequency: "monthly"
      )
      assert event.valid?
      assert_equal "FREQ=MONTHLY;BYMONTHDAY=16", event.rrule
      assert_equal [ 16, 16 ], IceCube::Schedule.from_yaml(event.recurrence_schedule).first(2).map(&:day)
    end

    test "builds yearly recurrence" do
      event = build_event(recurrence_frequency: "yearly", recurrence_interval: 1, recurrence_end_type: "never")
      assert event.valid?
      assert_equal "FREQ=YEARLY", event.rrule
    end

    test "builds recurrence with until end condition" do
      event = build_event(
        recurrence_frequency: "daily",
        recurrence_interval: 1,
        recurrence_end_type: "until",
        recurrence_until: "2026-06-30"
      )
      assert event.valid?
      assert_match(/UNTIL=20260630/, event.rrule)
    end

    test "setting frequency to none clears recurrence" do
      event = build_event(
        is_recurring: true,
        rrule: "FREQ=DAILY",
        recurrence_schedule: "---yaml---",
        recurrence_frequency: "none"
      )
      event.valid?
      assert_not event.is_recurring?
      assert_nil event.rrule
      assert_nil event.recurrence_schedule
    end

    # -- Recurrence: loading for form --

    test "load_recurrence_for_form parses weekly rrule" do
      event = build_event(rrule: "FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,WE")
      event.load_recurrence_for_form
      assert_equal "weekly", event.recurrence_frequency
      assert_equal "2", event.recurrence_interval.to_s
      assert_equal [ "MO", "WE" ], event.recurrence_days_of_week
      assert_equal "never", event.recurrence_end_type
    end

    test "load_recurrence_for_form parses count end condition" do
      event = build_event(rrule: "FREQ=DAILY;COUNT=5")
      event.load_recurrence_for_form
      assert_equal "daily", event.recurrence_frequency
      assert_equal "count", event.recurrence_end_type
      assert_equal "5", event.recurrence_count
    end

    test "load_recurrence_for_form parses until end condition" do
      event = build_event(rrule: "FREQ=MONTHLY;UNTIL=20260630T235959Z")
      event.load_recurrence_for_form
      assert_equal "monthly", event.recurrence_frequency
      assert_equal "until", event.recurrence_end_type
      assert_equal "2026-06-30", event.recurrence_until
    end

    test "load_recurrence_for_form sets none for blank rrule" do
      event = build_event(rrule: nil)
      event.load_recurrence_for_form
      assert_equal "none", event.recurrence_frequency
    end

    # -- Recurrence: description --

    test "recurrence_description for daily event" do
      event = build_event(is_recurring: true, rrule: "FREQ=DAILY")
      assert_equal "Daily", event.recurrence_description
    end

    test "recurrence_description for weekly event with days" do
      event = build_event(is_recurring: true, rrule: "FREQ=WEEKLY;BYDAY=MO,WE,FR")
      assert_equal "Weekly on Monday, Wednesday, Friday", event.recurrence_description
    end

    test "recurrence_description for monthly event with count" do
      event = build_event(is_recurring: true, rrule: "FREQ=MONTHLY;BYMONTHDAY=15;COUNT=12")
      assert_equal "Monthly on day 15, 12 times", event.recurrence_description
    end

    test "recurrence_description for yearly event" do
      event = build_event(is_recurring: true, rrule: "FREQ=YEARLY;INTERVAL=2")
      assert_equal "Every 2 years", event.recurrence_description
    end

    test "recurrence_description returns nil for non-recurring" do
      event = build_event(is_recurring: false)
      assert_nil event.recurrence_description
    end

    # -- Recurrence: editability --

    test "recurrence_editable? returns true for simple rrules" do
      event = build_event(rrule: "FREQ=WEEKLY;BYDAY=MO")
      assert event.recurrence_editable?
    end

    test "recurrence_editable? returns true for blank rrule" do
      event = build_event(rrule: nil)
      assert event.recurrence_editable?
    end

    test "recurrence_editable? returns false for complex rrules" do
      event = build_event(rrule: "FREQ=MONTHLY;BYDAY=MO;BYSETPOS=2")
      assert_not event.recurrence_editable?
    end

    test "alerts are read against the start they are saved with, blanks left out, each once and in order" do
      event = Time.use_zone("Amsterdam") do
        build_event(reminders: [ "", "1d@17:00", "75m", "75" ], starts_at: Time.zone.local(2026, 12, 1, 10), ends_at: Time.zone.local(2026, 12, 1, 11)).tap(&:save!)
      end

      assert_equal [ 75, 1020 ], event.reload.reminders
      assert_equal [ { minutes: 75, label: "1 hour 15 minutes before" }, { minutes: 1020, label: "The day before at 5:00 PM" } ],
        Time.use_zone("Amsterdam") { event.reminder_list }

      event.update!(reminders: [ "" ])
      assert_equal [], event.reload.reminders
    end

    test "an alert that can't be read, or one too many, is an error" do
      event = build_event(reminders: [ "soon" ])
      assert_not event.valid?
      assert_match "isn't an alert", event.errors[:reminders].first

      event = build_event(reminders: (1..11).map { "#{it}m" })
      assert_not event.valid?
      assert_includes event.errors[:reminders], "are more than 10"
    end

    test "all-day events treat date-only end strings as midnight, ending on the day before" do
      [ "UTC", "Eastern Time (US & Canada)", "Amsterdam" ].each do |zone|
        event = Time.use_zone(zone) do
          build_event(all_day: true, start_time: "2026-10-05", end_time: "2026-10-06").tap(&:save!)
        end

        assert_equal [ Time.utc(2026, 10, 5), Time.utc(2026, 10, 6) ], [ event.starts_at, event.ends_at ], zone
        assert_equal [ Date.new(2026, 10, 5), Date.new(2026, 10, 5) ], [ event.first_day, event.last_day ], zone

        backwards = Time.use_zone(zone) { build_event(all_day: true, start_time: "2026-10-06", end_time: "2026-10-05") }
        assert_not backwards.valid?, zone
        assert_includes backwards.errors[:ends_at], "must be after the start"
      end
    end

    test "update_occurrence stores an override and excludes the original slot" do
      standup = Time.use_zone("Amsterdam") do
        build_event(
          summary: "Standup",
          starts_at: Time.zone.local(2030, 1, 7, 9, 30),
          ends_at: Time.zone.local(2030, 1, 7, 9, 45),
          recurrence_frequency: "weekly",
          recurrence_days_of_week: [ "MO" ],
          recurrence_end_type: "never"
        ).tap(&:save!)
      end

      Time.use_zone("Amsterdam") do
        occ_time = standup.parse_occurrence_time("2030-01-14T09:30:00+01:00")
        assert standup.update_occurrence(occ_time, {
          summary: "Standup (moved)",
          start_time: "2030-01-15T11:00",
          end_time: "2030-01-15T11:30",
          location: "Room B"
        })

        schedule = IceCube::Schedule.from_yaml(standup.reload.recurrence_schedule)
        assert_equal [ Time.zone.local(2030, 1, 14, 9, 30) ], schedule.exception_times
        assert_equal 1, standup.active_recurrence_overrides.size

        occurrence = standup.occurrence_at(occ_time)
        assert occurrence.occurrence?
        assert occurrence.persisted?
        assert_equal "Standup (moved)", occurrence.summary
        assert_equal "Room B", occurrence.location
        assert_equal Time.zone.local(2030, 1, 15, 11, 0), occurrence.starts_at

        assert standup.update_occurrence(occ_time, { summary: "Standup (twice)" })
        assert_equal 1, standup.reload.active_recurrence_overrides.size
        assert_equal "Standup (twice)", standup.occurrence_at(occ_time).summary
      end
    end

    test "update_occurrence validates attributes without modifying the series" do
      standup = build_event(
        summary: "Standup",
        starts_at: Time.utc(2030, 1, 7, 9, 30),
        ends_at: Time.utc(2030, 1, 7, 9, 45),
        recurrence_frequency: "weekly",
        recurrence_end_type: "never"
      ).tap(&:save!)

      occ_time = standup.parse_occurrence_time("2030-01-14T09:30:00Z")
      assert_not standup.update_occurrence(occ_time, { summary: "", start_time: "2030-01-14T11:00", end_time: "2030-01-14T10:00" })
      assert_includes standup.errors[:summary], "can't be blank"
      assert_includes standup.errors[:ends_at], "must be after the start"
      assert_empty standup.reload.recurrence_overrides
    end

    test "exclude_occurrence skips one occurrence and replaces any previous override" do
      standup = Time.use_zone("Amsterdam") do
        build_event(
          summary: "Standup",
          starts_at: Time.zone.local(2030, 1, 7, 9, 30),
          ends_at: Time.zone.local(2030, 1, 7, 9, 45),
          recurrence_frequency: "weekly",
          recurrence_end_type: "never"
        ).tap(&:save!)
      end

      Time.use_zone("Amsterdam") do
        occ_time = standup.parse_occurrence_time("2030-01-14T09:30:00+01:00")
        assert standup.update_occurrence(occ_time, { summary: "Moved" })
        assert standup.exclude_occurrence(occ_time)

        standup.reload
        assert_empty standup.active_recurrence_overrides
        assert_equal [ "2030-01-14T09:30:00+01:00" ], standup.excluded_recurrence_ids
        assert_nil standup.occurrence_at(occ_time)
      end
    end

    test "editing series metadata preserves exceptions while moving start clears stale overrides" do
      standup = Time.use_zone("Amsterdam") do
        build_event(
          summary: "Standup",
          starts_at: Time.zone.local(2030, 1, 7, 9, 30),
          ends_at: Time.zone.local(2030, 1, 7, 9, 45),
          recurrence_frequency: "weekly",
          recurrence_days_of_week: [ "MO" ],
          recurrence_end_type: "never"
        ).tap(&:save!)
      end

      Time.use_zone("Amsterdam") do
        occ_time = standup.parse_occurrence_time("2030-01-14T09:30:00+01:00")
        assert standup.exclude_occurrence(occ_time)

        standup.load_recurrence_for_form
        assert standup.update(summary: "Daily standup", recurrence_frequency: "weekly", recurrence_days_of_week: [ "MO" ], recurrence_end_type: "never")
        assert_equal [ "2030-01-14T09:30:00+01:00" ], standup.reload.excluded_recurrence_ids
        assert_equal 1, IceCube::Schedule.from_yaml(standup.recurrence_schedule).exception_times.size

        assert standup.update(starts_at: Time.zone.local(2030, 1, 7, 10, 30), ends_at: Time.zone.local(2030, 1, 7, 10, 45),
          recurrence_frequency: "weekly", recurrence_days_of_week: [ "MO" ], recurrence_end_type: "never")
        assert_empty standup.reload.recurrence_overrides
        assert_empty IceCube::Schedule.from_yaml(standup.recurrence_schedule).exception_times
      end
    end

    test "occurrence_at, update_occurrence, and exclude_occurrence reject times outside the series or excluded on the server" do
      ics = <<~ICS
        BEGIN:VCALENDAR
        VERSION:2.0
        BEGIN:VEVENT
        UID:strict-occ@icloud
        DTSTART;TZID=Europe/Amsterdam:20300107T093000
        DTEND;TZID=Europe/Amsterdam:20300107T094500
        RRULE:FREQ=WEEKLY;BYDAY=MO;COUNT=3
        EXDATE;TZID=Europe/Amsterdam:20300114T093000
        SUMMARY:Standup
        END:VEVENT
        END:VCALENDAR
      ICS
      parsed = IcsParserService.new(ics, time_zone: "Amsterdam").parse
      standup = calendars_calendars(:personal).events.create!(parsed.except(:method).merge(is_recurring: true))

      Time.use_zone("Amsterdam") do
        valid_slot = standup.parse_occurrence_time("2030-01-21T09:30:00+01:00")
        wrong_day = standup.parse_occurrence_time("2030-01-08T09:30:00+01:00")
        after_count = standup.parse_occurrence_time("2030-01-28T09:30:00+01:00")
        server_excluded = standup.parse_occurrence_time("2030-01-14T09:30:00+01:00")

        assert_not_nil standup.occurrence_at(valid_slot)
        [ wrong_day, after_count, server_excluded ].each do |invalid_time|
          assert_nil standup.occurrence_at(invalid_time), "expected nil for #{invalid_time}"
          assert_not standup.update_occurrence(invalid_time, { summary: "Nope" })
          assert_includes standup.errors[:base], "Occurrence not found"
          standup.errors.clear
          assert_not standup.exclude_occurrence(invalid_time)
          assert_includes standup.errors[:base], "Occurrence not found"
          standup.errors.clear
        end
      end
    end

    test "saving all events keeps exceptions and overrides when a server-spelled rrule has the same meaning" do
      ics = <<~ICS
        BEGIN:VCALENDAR
        VERSION:2.0
        BEGIN:VEVENT
        UID:server-spelled@icloud
        DTSTART;TZID=Europe/Amsterdam:20300107T093000
        DTEND;TZID=Europe/Amsterdam:20300107T094500
        RRULE:BYDAY=FR,MO;WKST=MO;INTERVAL=1;FREQ=WEEKLY;UNTIL=20300630
        EXDATE;TZID=Europe/Amsterdam:20300111T093000
        SUMMARY:Standup
        END:VEVENT
        BEGIN:VEVENT
        UID:server-spelled@icloud
        RECURRENCE-ID;TZID=Europe/Amsterdam:20300114T093000
        DTSTART;TZID=Europe/Amsterdam:20300114T110000
        DTEND;TZID=Europe/Amsterdam:20300114T111500
        SUMMARY:Standup (moved)
        END:VEVENT
        END:VCALENDAR
      ICS
      parsed = IcsParserService.new(ics, time_zone: "Amsterdam").parse
      standup = calendars_calendars(:personal).events.create!(parsed.except(:method).merge(is_recurring: true))
      original_rrule = standup.rrule

      Time.use_zone("Amsterdam") do
        standup.load_recurrence_for_form
        assert standup.update(
          summary: "Team standup",
          recurrence_frequency: standup.recurrence_frequency,
          recurrence_interval: standup.recurrence_interval,
          recurrence_days_of_week: [ "MO", "FR" ],
          recurrence_end_type: standup.recurrence_end_type,
          recurrence_until: standup.recurrence_until
        )

        standup.reload
        assert_equal "Team standup", standup.summary
        assert_equal original_rrule, standup.rrule
        assert_equal 1, standup.active_recurrence_overrides.size
        assert_equal 2, IceCube::Schedule.from_yaml(standup.recurrence_schedule).exception_times.size

        # Actually changing the rule clears exceptions and overrides
        assert standup.update(
          recurrence_frequency: "weekly",
          recurrence_interval: 1,
          recurrence_days_of_week: [ "MO", "WE" ],
          recurrence_end_type: "until",
          recurrence_until: "2030-06-30"
        )
        assert_empty standup.reload.recurrence_overrides
        assert_empty IceCube::Schedule.from_yaml(standup.recurrence_schedule).exception_times
      end
    end

    test "only days of the week go into the rule, so nothing else reaches the calendar server" do
      event = build_event(recurrence_frequency: "weekly", recurrence_end_type: "never",
        recurrence_days_of_week: [ "mo", "MO;UNTIL=20300101\r\nATTENDEE:mailto:someone@example.com", "WE", "nonsense", "WE" ])
      event.calendar = calendars_calendars(:personal)
      event.valid?

      assert_equal "FREQ=WEEKLY;BYDAY=MO,WE", event.rrule
      assert_no_match(/ATTENDEE/, Caldav::EventIcalendar.new(event).to_ical)
    end

    private

    def build_event(overrides = {})
      defaults = {
        calendar: calendars_calendars(:personal),
        uid: "test-event-#{SecureRandom.hex(4)}",
        summary: "Test Event",
        starts_at: 1.hour.from_now,
        ends_at: 2.hours.from_now
      }

      Calendars::Event.new(defaults.merge(overrides))
    end
  end
end
