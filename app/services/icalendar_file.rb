# frozen_string_literal: true

require "timeout"

# iCalendar data as the gem reads it. What comes in by mail or from a calendar server is
# whatever someone wrote, so reading it costs no more than a page or a sync can wait for.
module IcalendarFile
  class Unreadable < StandardError; end

  # As large as an attachment: some calendars keep an event's files in it
  MAX_BYTES = 25.megabytes
  MAX_SECONDS = 10
  # A line goes on in the next one that starts with a space, past empty lines
  FOLD = /(?:\r?\n)+[ \t]/
  ZONE = /^BEGIN:VTIMEZONE\b.*?(?:^END:VTIMEZONE\b|\z)/mi
  REPEATS = /^\W*RRULE\b[^:\r\n]*:([^\r\n]*)\r?\n?/i
  # What summer and winter time change by
  ZONE_RULE_PARTS = %w[FREQ INTERVAL COUNT UNTIL WKST BYMONTH BYDAY BYMONTHDAY].freeze
  # The time of day, which Lotus writes too, and which of the days it is: one of each
  ONE_OF = { "BYSECOND" => 0..59, "BYMINUTE" => 0..59, "BYHOUR" => 0..23, "BYSETPOS" => -5..5 }.freeze
  LAST_DAYS = [ 31, 29, 31, 30, 31, 30, 31, 31, 30, 31, 30, 31 ].freeze

  # The calendars in it. Raises Unreadable when it is too long, or takes too long.
  def self.parse(data)
    data = data.to_s
    raise Unreadable, "longer than is read" if data.bytesize > MAX_BYTES

    within_time { Icalendar::Calendar.parse(with_yearly_zones(data)) }
  end

  def self.within_time(&)
    Timeout.timeout(MAX_SECONDS, &)
  rescue Timeout::Error
    raise Unreadable, "takes longer than is waited for"
  end

  # The gem lists every change of a time zone from its first one on, so a zone that changes
  # every second, or on a day that never comes, is never done. Those rules are left out.
  def self.with_yearly_zones(data)
    # Folded anywhere, also within a letter of more bytes
    data = data.b.gsub(FOLD, "").force_encoding(data.encoding)
    data = data.scrub unless data.valid_encoding?

    data.gsub(ZONE) { |zone| zone.gsub(REPEATS) { |line| yearly?($1) ? line : "" } }
  end
  private_class_method :with_yearly_zones

  def self.yearly?(rule)
    parts = rule.strip.upcase.split(";").to_h { |part| part.split("=", 2).then { |name, value| [ name, value.to_s ] } }
    return false unless parts["FREQ"] == "YEARLY" && (parts.keys - ZONE_RULE_PARTS - ONE_OF.keys).empty?
    return false if ONE_OF.any? { |part, range| parts[part] && !range.cover?(Integer(parts[part], 10, exception: false)) }
    return true unless parts["BYMONTHDAY"]

    months = parts["BYMONTH"].to_s.split(",").map(&:to_i).select { |month| month.between?(1, 12) }
    months = (1..12) if months.none?
    days = parts["BYMONTHDAY"].split(",").map { |day| day.to_i.abs }
    months.any? { |month| days.any? { |day| day.between?(1, LAST_DAYS[month - 1]) } }
  end
  private_class_method :yearly?
end
