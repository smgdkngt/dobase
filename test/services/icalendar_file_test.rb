# frozen_string_literal: true

require "test_helper"

class IcalendarFileTest < ActiveSupport::TestCase
  def invitation(zone_rule, rule: nil, start: "20270105T100000")
    <<~ICS
      BEGIN:VCALENDAR
      VERSION:2.0
      METHOD:REQUEST
      BEGIN:VTIMEZONE
      TZID:Somewhere
      BEGIN:STANDARD
      DTSTART:19701025T030000
      TZOFFSETFROM:+0200
      TZOFFSETTO:+0100
      #{zone_rule}
      END:STANDARD
      BEGIN:DAYLIGHT
      DTSTART:19700329T020000
      TZOFFSETFROM:+0100
      TZOFFSETTO:+0200
      RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU
      END:DAYLIGHT
      END:VTIMEZONE
      BEGIN:VEVENT
      UID:one@example.com
      DTSTART;TZID=Somewhere:#{start}
      DTEND;TZID=Somewhere:#{start.sub("T10", "T11")}
      SUMMARY:Lunch
      #{rule}
      END:VEVENT
      END:VCALENDAR
    ICS
  end

  def read(ics) = Timeout.timeout(4) { IcsParserService.new(ics, time_zone: "Europe/Amsterdam").parse }

  test "a time zone that changes all the time, or on a day that never comes, is read without that rule" do
    [ "FREQ=SECONDLY", "FREQ=MINUTELY", "FREQ=YEARLY;BYSECOND=1,2,3", "FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=30", "BYMONTHDAY=31;BYMONTH=4,6;FREQ=yearly", "FREQ=SEC\n ONDLY", "FREQ=YEARLY;BYHOUR=1,2,3", "FREQ=YEARLY;BYHOUR=99" ].each do |rule|
      assert_equal "Lunch", read(invitation("RRULE:#{rule}"))[:summary], rule
    end
  end

  test "the rules of real time zones stay" do
    [ "FREQ=YEARLY;BYMONTH=10;BYDAY=-1SU", "FREQ=YEARLY;INTERVAL=1;BYDAY=-1SU;BYMONTH=10", "FREQ=YEARLY;BYMONTH=10;BYMONTHDAY=25,26,27,28,29,30,31;BYDAY=SU", "FREQ=YEARLY;BYMONTH=10;BY\n DAY=-1SU",
      "FREQ=YEARLY;BYMINUTE=0;BYHOUR=3;BYDAY=-1SU;BYMONTH=10", "FREQ=YEARLY;BYMONTH=10;BYDAY=SU;BYSETPOS=-1" ].each do |rule|
      assert_equal Time.utc(2027, 1, 5, 9), read(invitation("RRULE:#{rule}"))[:starts_at], rule
      assert_equal Time.utc(2027, 7, 5, 8), read(invitation("RRULE:#{rule}", start: "20270705T100000"))[:starts_at], rule
    end
  end

  test "summer time as Lotus writes it is kept" do
    lotus = invitation("RRULE:FREQ=YEARLY;BYMINUTE=0;BYHOUR=3;BYDAY=-1SU;BYMONTH=10", start: "20270705T100000")
      .sub("RRULE:FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU", "RRULE:FREQ=YEARLY;BYMINUTE=0;BYHOUR=2;BYDAY=-1SU;BYMONTH=3")

    assert_equal Time.utc(2027, 7, 5, 8), read(lotus)[:starts_at]
  end

  test "a letter folded over two lines is one letter, and a zone folded in its name is a zone" do
    folded = invitation("RRULE:FREQ=SECONDLY").sub("SUMMARY:Lunch", "SUMMARY:Caf\xC3\n \xA9").sub("BEGIN:VTIMEZONE", "BEGIN:VTIME\n ZONE")

    assert_equal "Café", Timeout.timeout(4) { IcalendarFile.parse(folded) }.first.events.first.summary.to_s
  end

  test "a line goes on past an empty one" do
    { "SUMMARY:Lunch\n\n (!) at one" => "Lunch(!) at one", "SUMMARY:Lunch\r\n\r\n  and more" => "Lunch and more" }.each do |lines, summary|
      assert_equal summary, read(invitation(nil).sub("SUMMARY:Lunch", lines))[:summary]
    end
  end

  test "an event with a file in it is read" do
    assert_equal "Lunch", read(invitation(nil).sub("SUMMARY:Lunch", "SUMMARY:Lunch\nATTACH;ENCODING=BASE64;VALUE=BINARY:#{"QUJD" * 700_000}"))[:summary]
  end

  test "a series of more occurrences than anyone plans goes on without an end" do
    last_weekday = read(invitation(nil, rule: "RRULE:FREQ=MONTHLY;COUNT=99999999;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1"))
    daily = read(invitation(nil, rule: "RRULE:FREQ=DAILY;COUNT=99999999"))
    counted = read(invitation(nil, rule: "RRULE:FREQ=DAILY;COUNT=5"))

    [ last_weekday, daily ].each { |series| assert_not IceCube::Schedule.from_yaml(series[:recurrence_schedule]).terminating? }
    assert_equal 5, IceCube::Schedule.from_yaml(counted[:recurrence_schedule]).all_occurrences.size
  end

  test "what is longer than is read, or takes too long, is no calendar" do
    assert_raises(IcalendarFile::Unreadable) { IcalendarFile.parse("X" * (IcalendarFile::MAX_BYTES + 1)) }

    seconds = IcalendarFile::MAX_SECONDS
    silence_warnings { IcalendarFile.const_set(:MAX_SECONDS, 0.05) }
    assert_raises(IcalendarFile::Unreadable) { IcalendarFile.within_time { loop { } } }
  ensure
    silence_warnings { IcalendarFile.const_set(:MAX_SECONDS, seconds) } if seconds
  end
end
