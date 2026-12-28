# frozen_string_literal: true

require "icalendar"
require "icalendar/tzinfo"

module Caldav
  # The iCalendar object for one event, as CalDAV servers store it: no METHOD (RFC 4791),
  # times in UTC, a series in the time zone it repeats in, and the exceptions of a synced
  # series kept as they were. When those can't be read (IcalendarFile::Unreadable) there is nothing
  # to push: without them the server would lose them.
  class EventIcalendar
    def initialize(event)
      @event = event
    end

    def to_ical
      build_icalendar(@event)
    end

    private

    def build_icalendar(event)
      cal = Icalendar::Calendar.new
      cal.prodid = "-//#{Rails.application.config.x.app.name}//Calendar//EN"

      vevent = Icalendar::Event.new
      vevent.uid = event.uid
      vevent.summary = event.summary
      vevent.description = event.description if event.description.present?
      vevent.location = event.location if event.location.present?

      zone = event.all_day? ? nil : series_zone(event)

      if event.all_day?
        vevent.dtstart = Icalendar::Values::Date.new(event.first_day)
        vevent.dtend = Icalendar::Values::Date.new(event.last_day + 1)
      elsif zone
        # A series in UTC would move an hour for everyone when the clocks change
        vevent.dtstart = local_value(event.starts_at, zone)
        vevent.dtend = local_value(event.ends_at, zone)
        cal.add_timezone(zone.tzinfo.ical_timezone(event.starts_at))
      else
        vevent.dtstart = utc_value(event.starts_at)
        vevent.dtend = utc_value(event.ends_at)
      end

      vevent.status = event.status.upcase if event.status.present?

      if event.is_recurring? && event.rrule.present?
        vevent.rrule = [ Icalendar::Values::Recur.new(event.rrule) ]
      end

      add_organizer_and_attendees(vevent, event)

      add_alarms(vevent, event)
      vevent.dtstamp = utc_value(Time.current)

      cal.add_event(vevent)
      add_exceptions(cal, vevent, event, zone) if event.is_recurring? && event.rrule.present?
      cal.to_ical
    end

    # The event's alerts as VALARMs. One the server had already for the same moment goes back as it
    # came (its UID, whether it was acknowledged, what Apple marks on it), and one that is no alert
    # Dobase shows (ACTION:NONE, an e-mail) goes back untouched: those are the calendar app's.
    def add_alarms(vevent, event)
      kept = original_alarms(event)
      by_minutes = kept.each_with_object({}) do |alarm, found|
        minutes = Calendars::Reminder.minutes_of_alarm(alarm, starts_at: event.starts_at, ends_at: event.ends_at)
        minutes.nil? ? vevent.alarms << alarm : found[minutes] ||= alarm
      end
      event.reminders.each do |minutes|
        vevent.alarms << (by_minutes[minutes] || Calendars::Reminder.alarm(minutes, event.summary))
      end
    end

    def original_alarms(event)
      return [] if event.raw_icalendar.blank?

      original = IcalendarFile.parse(event.raw_icalendar.to_s).first
      series = original&.events&.find { |component| component.uid.to_s == event.uid && component.recurrence_id.nil? }
      series ? series.alarms : []
    rescue Icalendar::Parser::ParseError, ArgumentError => e
      Rails.logger.warn("Couldn't read the alerts of event #{event.uid}: #{e.message}")
      []
    end

    def utc_value(time)
      Icalendar::Values::DateTime.new(time.utc, "tzid" => "UTC")
    end

    def local_value(time, zone)
      Icalendar::Values::DateTime.new(time.in_time_zone(zone), "tzid" => zone.tzinfo.name)
    end

    # The time zone a series repeats in: the one its schedule was made in, which is the zone it was
    # synced with or the zone of whoever made it here. Nil for a single event and for a series in UTC.
    def series_zone(event)
      return unless event.is_recurring? && event.rrule.present?

      start = IceCube::Schedule.from_yaml(event.recurrence_schedule).start_time if event.recurrence_schedule.present?
      zone = start.respond_to?(:time_zone) ? start.time_zone : ActiveSupport::TimeZone[event.calendar.account.tool.owner.timezone.to_s]
      zone unless zone.nil? || zone.tzinfo.name.in?(%w[UTC Etc/UTC])
    rescue StandardError => e
      Rails.logger.warn("Couldn't read the time zone of event #{event.uid}: #{e.message}")
      nil
    end

    def add_exceptions(cal, vevent, event, zone)
      original_exdates, original_overrides = original_exceptions(cal, vevent, event)

      emitted_exdates = Set.new
      original_exdates.each do |exdate|
        key = ical_occurrence_key(exdate, event)
        next if key && emitted_exdates.include?(key)

        vevent.append_exdate(exdate)
        emitted_exdates.add(key) if key
      end

      excluded_keys = Set.new
      event.excluded_recurrence_ids.each do |recurrence_id|
        time = event.parse_occurrence_time(recurrence_id)
        next unless time

        key = event.occurrence_key(time)
        excluded_keys.add(key)
        next if emitted_exdates.include?(key)

        vevent.append_exdate(ical_recurrence_value(time, event, zone))
        emitted_exdates.add(key)
      end

      original_by_key = original_overrides.each_with_object({}) do |occurrence, by_key|
        key = ical_occurrence_key(occurrence.recurrence_id, event)
        by_key[key] = occurrence if key
      end

      emitted_overrides = Set.new
      event.active_recurrence_overrides.each do |override|
        rec_time = event.parse_occurrence_time(override["recurrence_id"])
        next unless rec_time

        key = event.occurrence_key(rec_time)
        emitted_overrides.add(key)
        cal.add_event(build_override_vevent(override, rec_time, event, zone, original_by_key[key]))
      end

      original_overrides.each do |occurrence|
        key = ical_occurrence_key(occurrence.recurrence_id, event)
        next if key && (emitted_overrides.include?(key) || excluded_keys.include?(key))

        cal.add_event(occurrence)
      end
    end

    def original_exceptions(cal, vevent, event)
      return [ [], [] ] if event.raw_icalendar.blank?

      original = IcalendarFile.parse(event.raw_icalendar.to_s).first
      return [ [], [] ] unless original

      same_event = original.events.select { |component| component.uid.to_s == event.uid }
      series = same_event.find { |component| component.recurrence_id.nil? }
      return [ [], [] ] unless series && same_start?(series, event)

      vevent.rdate = series.rdate
      described = cal.timezones.map { |timezone| timezone.tzid.to_s }
      original.timezones.each { |timezone| cal.add_timezone(timezone) unless timezone.tzid.to_s.in?(described) }
      [ Array(series.exdate).flatten, same_event.select(&:recurrence_id) ]
    rescue Icalendar::Parser::ParseError, ArgumentError => e
      Rails.logger.warn("Couldn't keep the exceptions of event #{event.uid}: #{e.message}")
      [ [], [] ]
    end

    def add_organizer_and_attendees(vevent, event)
      if event.organizer_email.present?
        vevent.organizer = Icalendar::Values::CalAddress.new("mailto:#{event.organizer_email}",
          { "cn" => event.organizer_name.presence }.compact)
      end

      event.attendees.each do |attendee|
        vevent.append_attendee Icalendar::Values::CalAddress.new("mailto:#{attendee["email"]}",
          { "cn" => attendee["name"].presence, "partstat" => attendee["status"].presence&.upcase || "NEEDS-ACTION" }.compact)
      end
    end

    def build_override_vevent(override, rec_time, event, zone, base)
      vevent = base || Icalendar::Event.new
      vevent.uid = event.uid
      vevent.recurrence_id ||= ical_recurrence_value(rec_time, event, zone)
      vevent.summary = override["summary"].presence || event.summary
      vevent.description = override["description"].presence
      vevent.location = override["location"].presence
      vevent.status = event.status.upcase if vevent.status.blank? && event.status.present?
      add_organizer_and_attendees(vevent, event) unless base

      starts_at = Time.iso8601(override["starts_at"])
      ends_at = Time.iso8601(override["ends_at"])
      if override["all_day"]
        first = starts_at.utc.to_date
        last = ends_at.utc.to_date
        vevent.dtstart = Icalendar::Values::Date.new(first)
        vevent.dtend = Icalendar::Values::Date.new(last > first ? last : first + 1)
      elsif zone
        vevent.dtstart = local_value(starts_at, zone)
        vevent.dtend = local_value(ends_at, zone)
      else
        vevent.dtstart = utc_value(starts_at)
        vevent.dtend = utc_value(ends_at)
      end

      vevent.dtstamp = utc_value(Time.current)
      vevent
    end

    def ical_recurrence_value(time, event, zone)
      if event.all_day?
        Icalendar::Values::Date.new(time.utc.to_date)
      elsif zone
        local_value(time, zone)
      else
        utc_value(time)
      end
    end

    def ical_occurrence_key(value, event)
      return nil unless value

      if event.all_day?
        value.respond_to?(:to_date) ? value.to_date.iso8601 : value.to_time.utc.to_date.iso8601
      else
        value.to_time.to_i
      end
    rescue ArgumentError, NoMethodError
      nil
    end

    def same_start?(series, event)
      if event.all_day?
        series.dtstart.is_a?(Icalendar::Values::Date) && series.dtstart.to_date == event.first_day
      else
        !series.dtstart.is_a?(Icalendar::Values::Date) && series.dtstart.to_time == event.starts_at
      end
    end
  end
end
