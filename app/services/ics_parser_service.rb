# frozen_string_literal: true

require "icalendar"
require "ice_cube"

class IcsParserService
  # A COUNT is worked through from the first occurrence on. This many is every day for 27
  # years; a series of more goes on without an end.
  MAX_COUNT = 10_000
  # With BYSETPOS they are worked through one by one: every last weekday of the month for 80 years
  MAX_PICKED_COUNT = 1_000

  # time_zone: the zone of floating times ("DTSTART:20260905T110000") and of time zones
  # that can't be looked up
  def initialize(ics_data, time_zone: nil)
    @ics_data = ics_data
    @time_zone = ActiveSupport::TimeZone[time_zone.presence || "UTC"] || ActiveSupport::TimeZone["UTC"]
  end

  def parse
    return empty_result if @ics_data.blank?

    IcalendarFile.within_time { read }
  rescue Icalendar::Parser::ParseError, StandardError => e
    Rails.logger.warn("Failed to parse ICS data: #{e.message}")
    empty_result
  end

  # What an invitation is about, and how new it is. occurrence_ids is nil when it's about the
  # whole event; otherwise it only changes those occurrences of a series, to what occurrences says.
  # moved_ids are the occurrences an invitation for the whole series says something else about.
  def revision
    return {} if @ics_data.blank?

    IcalendarFile.within_time { read_revision }
  rescue Icalendar::Parser::ParseError, StandardError => e
    Rails.logger.warn("Failed to parse ICS data: #{e.message}")
    {}
  end

  private

  def read_revision
    calendar = IcalendarFile.parse(@ics_data).first
    event = calendar && main_event(calendar)
    return {} unless event

    @timezones = calendar.timezones
    changed = calendar.events.select { |component| component.recurrence_id && component.uid.to_s == event.uid.to_s }
    changed_ids = changed.filter_map { |component| parse_datetime(component.recurrence_id)&.to_i }
    {
      sequence: event.sequence.to_i,
      # icalendar fills in the current time where there is none
      written_at: (parse_datetime(event.dtstamp) if @ics_data.match?(/^DTSTAMP/i)),
      occurrence_ids: (changed_ids if event.recurrence_id),
      moved_ids: event.recurrence_id ? [] : changed_ids,
      occurrences: event.recurrence_id ? parse_overrides(changed) : []
    }
  end

  # A series comes with its moved and cancelled occurrences, which have a RECURRENCE-ID
  def main_event(calendar)
    calendar.events.find { |component| component.recurrence_id.nil? } || calendar.events.first
  end

  def read
    calendars = IcalendarFile.parse(@ics_data)
    return empty_result if calendars.empty?

    calendar = calendars.first
    @timezones = calendar.timezones
    event = main_event(calendar)
    return empty_result unless event

    overrides = calendar.events.select { |component| component.recurrence_id && component.uid.to_s == event.uid.to_s && component != event }

    {
      uid: event.uid.to_s,
      method: calendar.ip_method&.to_s,
      summary: event.summary.to_s,
      description: event.description&.to_s,
      location: event.location&.to_s,
      starts_at: parse_datetime(event.dtstart),
      ends_at: parse_end_datetime(event),
      all_day: all_day?(event),
      organizer_email: extract_email(event.organizer),
      organizer_name: extract_name(event.organizer),
      attendees: parse_attendees(event.attendee),
      rrule: extract_rrule(event),
      recurrence_schedule: build_schedule(event, overrides),
      recurrence_overrides: event.rrule.present? ? parse_overrides(overrides) : [],
      status: event.status&.to_s&.downcase,
      reminders: parse_reminders(event),
      raw_icalendar: @ics_data
    }
  end

  # The event's alerts (VALARM) as minutes before its start; one that is no alert to show
  # (ACTION:NONE, an e-mail) is left out here and kept on the server (Caldav::EventIcalendar)
  def parse_reminders(event)
    starts_at = parse_datetime(event.dtstart)
    ends_at = parse_end_datetime(event)
    event.alarms.filter_map { |alarm| Calendars::Reminder.minutes_of_alarm(alarm, starts_at: starts_at, ends_at: ends_at) }.uniq.sort
  end

  def empty_result
    {
      uid: nil,
      method: nil,
      summary: nil,
      description: nil,
      location: nil,
      starts_at: nil,
      ends_at: nil,
      all_day: false,
      organizer_email: nil,
      organizer_name: nil,
      attendees: [],
      rrule: nil,
      recurrence_schedule: nil,
      recurrence_overrides: [],
      status: nil,
      reminders: [],
      raw_icalendar: @ics_data
    }
  end

  # A time in its own time zone, so a series built on it keeps its local time
  # after a change to or from summer time
  def parse_datetime(dt, zone: @time_zone)
    return nil unless dt

    # A date is the same day everywhere, so it's kept at midnight UTC, like all-day events
    if dt.is_a?(Icalendar::Values::Date)
      dt.to_date.in_time_zone("UTC")
    elsif dt.respond_to?(:value) && dt.value.respond_to?(:time_zone)
      dt.value.to_time.in_time_zone(dt.value.time_zone)
    elsif dt.respond_to?(:value) && dt.value.is_a?(::DateTime)
      time = dt.value
      if (timezone = described_timezone(dt))
        # In a time zone the calendar describes itself, like the "W. Europe Standard Time" of every
        # invitation from Exchange: icalendar worked out the offset from that description
        time.to_time.in_time_zone(zone_like(timezone, time) || zone)
      else
        # Floating, or in a time zone that can't be looked up: the time on the clock in the given zone
        zone.local(time.year, time.month, time.day, time.hour, time.min, time.sec)
      end
    elsif dt.respond_to?(:to_time)
      dt.to_time.in_time_zone(zone)
    else
      zone.parse(dt.to_s)
    end
  rescue ArgumentError
    nil
  end

  # The VTIMEZONE a time refers to with its TZID, if the calendar has it
  def described_timezone(dt)
    tzid = Array(dt.ical_params["tzid"]).first.to_s
    return if tzid.blank?

    @timezones.to_a.find { |timezone| timezone.tzid.to_s.casecmp?(tzid) }
  end

  # A zone Rails knows that keeps the same time as a VTIMEZONE in the year after the given time, so
  # a series in it changes to and from summer time on the same days. The zone Windows means by the
  # name comes first, then the given zone.
  def zone_like(timezone, time)
    clock = ::DateTime.new(time.year, time.month, time.day, time.hour, time.min, time.sec)
    months = (0..11).map { |count| clock >> count }
    offsets = months.map { |month| offset_seconds(timezone.offset_for_local(month)) }

    windows = ActiveSupport::TimeZone[Icalendar::Offset::WindowsToIana::WINDOWS_TO_IANA[timezone.tzid.to_s].to_s]
    [ windows, @time_zone, *ActiveSupport::TimeZone.all ].compact.find do |candidate|
      months.zip(offsets).all? do |month, offset|
        candidate.local(month.year, month.month, month.day, month.hour, month.min, month.sec).utc_offset == offset
      end
    end
  end

  def offset_seconds(offset)
    return 0 unless offset.respond_to?(:hours)

    seconds = offset.hours * 3600 + offset.minutes * 60 + offset.seconds
    offset.behind? ? -seconds : seconds
  end

  def parse_end_datetime(event)
    if event.dtend.present?
      parse_datetime(event.dtend)
    elsif event.duration.present?
      starts = parse_datetime(event.dtstart)
      starts + parse_duration(event.duration) if starts
    elsif all_day?(event)
      # All-day event with no end date defaults to 1 day
      starts = parse_datetime(event.dtstart)
      starts + 1.day if starts
    else
      parse_datetime(event.dtstart)
    end
  end

  # icalendar hands a DURATION over in parts (PT1H30M, P2D, P1W)
  def parse_duration(duration)
    return 0.seconds unless duration.respond_to?(:weeks)

    length = duration.weeks.weeks + duration.days.days + duration.hours.hours + duration.minutes.minutes + duration.seconds.seconds
    duration.past? ? -length : length
  end

  def all_day?(event)
    return false unless event.dtstart
    event.dtstart.is_a?(Icalendar::Values::Date)
  end

  def extract_email(cal_address)
    return nil unless cal_address

    if cal_address.respond_to?(:to_s)
      addr = cal_address.to_s
      addr.gsub(/^mailto:/i, "").strip
    else
      nil
    end
  end

  def extract_name(cal_address)
    return nil unless cal_address

    if cal_address.respond_to?(:ical_params) && cal_address.ical_params
      params = cal_address.ical_params
      cn = (params["cn"] || []).first
      cn&.to_s
    else
      nil
    end
  end

  def parse_attendees(attendees)
    return [] unless attendees

    Array(attendees).filter_map do |attendee|
      email = extract_email(attendee)
      next unless email.present?

      params = attendee.respond_to?(:ical_params) ? (attendee.ical_params || {}) : {}

      {
        "email" => email,
        "name" => (params["cn"] || []).first&.to_s,
        "status" => (params["partstat"] || []).first&.to_s&.downcase,
        "role" => (params["role"] || []).first&.to_s&.downcase,
        "rsvp" => (params["rsvp"] || []).first&.to_s&.downcase == "true"
      }
    end
  end

  def extract_rrule(event)
    return nil unless event.rrule.present?

    rrule = event.rrule.first
    return nil unless rrule

    if rrule.respond_to?(:value_ical)
      rrule.value_ical
    elsif rrule.respond_to?(:to_s)
      rrule.to_s
    else
      nil
    end
  end

  # The occurrences that were moved or changed; cancelled ones are only left out of the series
  def parse_overrides(overrides)
    overrides.filter_map do |override|
      next if override.status.to_s.casecmp?("CANCELLED")

      recurrence_id = parse_datetime(override.recurrence_id)
      starts_at = parse_datetime(override.dtstart)
      next unless recurrence_id && starts_at

      {
        "recurrence_id" => recurrence_id.iso8601,
        "starts_at" => starts_at.iso8601,
        "ends_at" => parse_end_datetime(override).iso8601,
        "all_day" => all_day?(override),
        "summary" => override.summary&.to_s,
        "description" => override.description&.to_s,
        "location" => override.location&.to_s
      }
    end
  end

  def build_schedule(event, overrides = [])
    return nil unless event.rrule.present?

    start_time = parse_datetime(event.dtstart)
    return nil unless start_time

    schedule = IceCube::Schedule.new(start_time)

    event.rrule.each do |rrule|
      ice_cube_rules(rrule, start_time).each { |rule| schedule.add_recurrence_rule(rule) }
    end

    # Add exception dates (EXDATE)
    if event.exdate.present?
      event.exdate.each do |exdate|
        Array(exdate).each do |date|
          parsed = parse_datetime(date, zone: start_time.time_zone)
          schedule.add_exception_time(parsed) if parsed
        end
      end
    end

    # Moved and cancelled occurrences are left out where they were
    overrides.each do |override|
      original = parse_datetime(override.recurrence_id, zone: start_time.time_zone)
      schedule.add_exception_time(original) if original
    end

    schedule.to_yaml
  rescue StandardError => e
    Rails.logger.warn("Failed to build IceCube schedule: #{e.message}")
    nil
  end

  # One rule for an RRULE, or several that together fall on the days its BYSETPOS picks
  def ice_cube_rules(rrule, start_time)
    positions = Array(extract_rrule_param(rrule, :by_set_position)).map(&:to_i)
    return [ parse_rrule_to_ice_cube(rrule, start_time) ].compact if positions.empty?

    picks = set_position_days(rrule, positions)
    unless picks
      # Repeating on every listed day would fill the calendar with events that aren't there
      Rails.logger.warn("Can't work out RRULE #{rrule.value_ical}: only its first occurrence is shown")
      return []
    end
    return [ parse_rrule_to_ice_cube(rrule, start_time, on: picks.first) ].compact if picks.one?

    # IceCube counts per rule, so a COUNT becomes the time of the last occurrence of them together
    rules = picks.filter_map { |pick| parse_rrule_to_ice_cube(rrule, start_time, on: pick, count: false) }
    if (count = count_of(rrule, most: MAX_PICKED_COUNT))
      last = IceCube::Schedule.new(start_time) { |together| rules.each { |rule| together.add_recurrence_rule(rule) } }.first(count.to_i).last&.start_time
      return [] unless last

      rules.each { |rule| rule.until(last) }
    end
    rules
  end

  # What BYSETPOS picks from the weekdays listed in BYDAY, in a month: the nth of a single weekday
  # (the second Tuesday), or for several weekdays (the last weekday, the first day of the weekend)
  # the days of the month the nth of them can be, each with the weekdays it has to be then. The last
  # weekday is the last day of the month from Monday to Friday, or a Friday one or two days before it.
  # Nil when IceCube has no way of saying it.
  def set_position_days(rrule, positions)
    frequency = extract_rrule_param(rrule, :frequency).to_s.upcase
    in_a_month = frequency == "MONTHLY" || (frequency == "YEARLY" && extract_rrule_param(rrule, :by_month).present?)
    listed = Array(extract_rrule_param(rrule, :by_day)).map { |day| day.to_s.upcase }
    others = %i[by_month_day by_year_day by_week_number].any? { |param| extract_rrule_param(rrule, param).present? }
    return unless in_a_month && listed.any? && listed.all? { |day| day.match?(/\A[A-Z]{2}\z/) && day_symbol(day) } && !others
    return if positions.any?(&:zero?)

    days = listed.map { |day| day_symbol(day) }.uniq
    return [ { day_of_week: { days.first => positions } } ] if days.one?
    # Every month has four of each weekday in its first and its last 28 days
    return if positions.any? { |position| position.abs > days.size * 4 }

    wdays = days.map { |day| Date::DAYNAMES.index(day.to_s.capitalize) }
    picks = Hash.new { |hash, day_of_month| hash[day_of_month] = [] }
    positions.each do |position|
      direction = position <=> 0
      (1..28).to_a.product(wdays).each do |nth, wday|
        # The listed days from the start (or the end) of the month up to its nth day, when that is a wday
        listed_so_far = nth.times.count { |back| wdays.include?((wday - back * direction) % 7) }
        picks[nth * direction] << wday if listed_so_far == position.abs
      end
    end
    picks.map { |day_of_month, on_wdays| { day_of_month: day_of_month, day: on_wdays.uniq } }
  end

  # on: the days BYSETPOS picked, instead of every day in BYDAY
  def parse_rrule_to_ice_cube(rrule, start_time, on: nil, count: true)
    # Extract RRULE components
    freq = extract_rrule_param(rrule, :frequency) || extract_rrule_param(rrule, :freq)
    return nil unless freq

    rule = case freq.to_s.upcase
    when "DAILY"
      IceCube::Rule.daily
    when "WEEKLY"
      IceCube::Rule.weekly
    when "MONTHLY"
      IceCube::Rule.monthly
    when "YEARLY"
      IceCube::Rule.yearly
    else
      return nil
    end

    # Interval
    interval = extract_rrule_param(rrule, :interval)
    rule = rule.interval(interval.to_i) if interval.to_i > 1

    # Count
    count = count_of(rrule) if count
    rule = rule.count(count.to_i) if count

    # Until
    until_date = extract_rrule_param(rrule, :until)
    if until_date
      parsed_until = parse_datetime(until_date, zone: start_time.time_zone)
      rule = rule.until(parsed_until) if parsed_until
    end

    # By day (BYDAY — handles weekly days and monthly nth-weekday)
    byday = extract_rrule_param(rrule, :by_day) || extract_rrule_param(rrule, :byday)
    if on
      rule = rule.day_of_week(on[:day_of_week]) if on[:day_of_week]
      rule = rule.day_of_month(on[:day_of_month]).day(*on[:day]) if on[:day_of_month]
    elsif byday.present?
      ordinal_days, plain_days = Array(byday).partition { |d| d.to_s =~ /^-?\d+[A-Z]{2}$/ }

      # Ordinal days like "1TH" (1st Thursday) → day_of_week for monthly rules
      if ordinal_days.any?
        ordinal_days.each do |d|
          d.to_s =~ /^(-?\d+)([A-Z]{2})$/
          week_num = $1.to_i
          day_sym = day_symbol($2)
          rule = rule.day_of_week(day_sym => [ week_num ]) if day_sym
        end
      end

      # Plain days like "MO", "TH" → day for weekly rules
      if plain_days.any?
        days = plain_days.map { |d| day_symbol(d) }.compact
        rule = rule.day(*days) if days.any?
      end
    end

    # By month day
    bymonthday = extract_rrule_param(rrule, :by_month_day) || extract_rrule_param(rrule, :bymonthday)
    if bymonthday.present?
      days = Array(bymonthday).map(&:to_i)
      rule = rule.day_of_month(*days) if days.any?
    end

    # By month
    bymonth = extract_rrule_param(rrule, :by_month) || extract_rrule_param(rrule, :bymonth)
    if bymonth.present?
      months = Array(bymonth).map(&:to_i)
      rule = rule.month_of_year(*months) if months.any?
    end

    rule
  rescue StandardError => e
    Rails.logger.warn("Failed to parse RRULE: #{e.message}")
    nil
  end

  def count_of(rrule, most: MAX_COUNT)
    count = extract_rrule_param(rrule, :count)
    count if count && count.to_i <= most
  end

  def extract_rrule_param(rrule, param)
    rrule.send(param) if rrule.respond_to?(param)
  end

  def day_symbol(day_str)
    day_map = {
      "SU" => :sunday,
      "MO" => :monday,
      "TU" => :tuesday,
      "WE" => :wednesday,
      "TH" => :thursday,
      "FR" => :friday,
      "SA" => :saturday
    }

    # Handle cases like "1MO" (first Monday) - extract just the day part
    day_code = day_str.to_s.upcase.gsub(/[^A-Z]/, "")
    day_map[day_code]
  end
end
