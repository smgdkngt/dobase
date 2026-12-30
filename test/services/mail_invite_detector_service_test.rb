# frozen_string_literal: true

require "test_helper"

class MailInviteDetectorServiceTest < ActiveSupport::TestCase
  setup do
    @message = mails_messages(:inbox_unread)
  end

  test "creates an invite from an .ics attachment" do
    attach_ics <<~ICS
      BEGIN:VCALENDAR
      VERSION:2.0
      PRODID:-//Test//Test//EN
      METHOD:REQUEST
      BEGIN:VEVENT
      UID:planning-123@example.com
      DTSTART:20261001T090000Z
      DTEND:20261001T100000Z
      SUMMARY:Quarterly planning
      LOCATION:Room 4
      ORGANIZER;CN=Olivia Organizer:mailto:olivia@example.com
      ATTENDEE;CN=Alice;PARTSTAT=ACCEPTED;ROLE=REQ-PARTICIPANT:mailto:alice@example.com
      ATTENDEE;CN=Test User;PARTSTAT=NEEDS-ACTION;ROLE=REQ-PARTICIPANT;RSVP=TRUE:mailto:testuser@example.com
      END:VEVENT
      END:VCALENDAR
    ICS

    assert_difference -> { @message.calendar_invites.count }, 1 do
      MailInviteDetectorService.new(@message).detect_and_create_invite
    end

    invite = @message.calendar_invites.find_by!(uid: "planning-123@example.com")
    assert_equal [ "REQUEST", "pending" ], [ invite.method, invite.status ]
    assert_equal [ "Quarterly planning", "Room 4" ], [ invite.summary, invite.location ]
    assert_equal [ Time.utc(2026, 10, 1, 9), Time.utc(2026, 10, 1, 10) ], [ invite.starts_at, invite.ends_at ]
    assert_equal [ "olivia@example.com", "Olivia Organizer" ], [ invite.organizer_email, invite.organizer_name ]
    assert_equal [
      { "email" => "alice@example.com", "name" => "Alice", "status" => "accepted", "role" => "req-participant", "rsvp" => false },
      { "email" => "testuser@example.com", "name" => "Test User", "status" => "needs-action", "role" => "req-participant", "rsvp" => true }
    ], invite.attendees
  end

  test "stores an all-day invite from midnight UTC on its first day, like all-day events, in any zone" do
    attach_ics <<~ICS
      BEGIN:VCALENDAR
      VERSION:2.0
      PRODID:-//Test//Test//EN
      METHOD:REQUEST
      BEGIN:VEVENT
      UID:offsite-123@example.com
      DTSTART;VALUE=DATE:20261001
      DTEND;VALUE=DATE:20261003
      SUMMARY:Offsite
      END:VEVENT
      END:VCALENDAR
    ICS

    Time.use_zone("America/Los_Angeles") { MailInviteDetectorService.new(@message).detect_and_create_invite }

    invite = @message.calendar_invites.find_by!(uid: "offsite-123@example.com")
    assert invite.all_day?
    assert_equal [ Time.utc(2026, 10, 1), Time.utc(2026, 10, 3) ], [ invite.starts_at, invite.ends_at ]
    Time.use_zone("America/Los_Angeles") do
      assert_equal [ Date.new(2026, 10, 1), Date.new(2026, 10, 2) ], [ invite.first_day, invite.last_day ]
    end
  end

  test "keeps non-ASCII text from an .ics attachment" do
    attach_ics <<~ICS
      BEGIN:VCALENDAR
      VERSION:2.0
      PRODID:-//Test//Test//EN
      METHOD:REQUEST
      BEGIN:VEVENT
      UID:koffie-456@example.com
      DTSTART:20261002T140000Z
      DTEND:20261002T150000Z
      SUMMARY:Koffie bij Café de Jaren
      ORGANIZER;CN=José García:mailto:jose@example.com
      END:VEVENT
      END:VCALENDAR
    ICS

    invite = MailInviteDetectorService.new(@message).detect_and_create_invite.reload

    assert_equal [ "Koffie bij Café de Jaren", "José García" ], [ invite.summary, invite.organizer_name ]
    assert_includes invite.raw_icalendar, "Café de Jaren"
  end

  test "a cancellation is saved and closes the earlier invitation" do
    pending = mails_messages(:inbox_read).calendar_invites.create!(uid: "standup-9@example.com", method: "REQUEST", status: "pending", summary: "Standup",
      organizer_email: "Sender@example.com")
    attach_ics <<~ICS
      BEGIN:VCALENDAR
      VERSION:2.0
      PRODID:-//Test//Test//EN
      METHOD:CANCEL
      BEGIN:VEVENT
      UID:standup-9@example.com
      DTSTART:20261001T090000Z
      DTEND:20261001T093000Z
      SUMMARY:Standup
      STATUS:CANCELLED
      END:VEVENT
      END:VCALENDAR
    ICS

    invite = MailInviteDetectorService.new(@message).detect_and_create_invite

    assert_equal [ "CANCEL", "cancelled" ], [ invite.method, invite.status ]
    assert pending.reload.cancelled?
  end

  test "a cancellation closes the invitation when it comes from the organizer's side, not from another guest" do
    group = [ "ORGANIZER;CN=Team:mailto:c_1a2b@group.calendar.example.net" ]
    { "boss@example.com" => true, "secretary@example.com" => true, "guest@elsewhere.example" => false }.each do |sender, closes|
      Calendars::Invite.delete_all
      invitation = detect(:inbox_unread, meeting_ics("REQUEST", *group), from: "boss@example.com")
      detect(:inbox_read, meeting_ics("CANCEL", *group, sequence: 1), from: sender)

      assert_equal closes, invitation.reload.cancelled?, sender
    end
  end

  test "at a mail service anyone can join, only the organizer's own address calls a meeting off" do
    [ [ "boss@gmail.com", "Boss@gmail.com", true ], [ "boss@gmail.com", "someone@gmail.com", false ],
      [ "boss@gmail.com", "boss@googlemail.com", false ], [ "b@yahoo.co.uk", "a@yahoo.co.uk", false ] ].each do |organizer, sender, closes|
      Calendars::Invite.delete_all
      group = [ "ORGANIZER;CN=Boss:mailto:#{organizer}" ]
      invitation = detect(:inbox_unread, meeting_ics("REQUEST", *group), from: organizer)
      detect(:inbox_read, meeting_ics("CANCEL", *group, sequence: 1), from: sender)

      assert_equal closes, invitation.reload.cancelled?, sender
    end
  end

  test "whichever of an invitation and a cancellation is newer counts, in whatever order they are read" do
    cancellation = meeting_ics("CANCEL", sequence: 1)
    [ [ 0, "cancelled" ], [ 2, "pending" ] ].each do |sequence, status|
      [ false, true ].each do |cancellation_first|
        Calendars::Invite.delete_all
        detect(:inbox_read, cancellation) if cancellation_first
        invitation = detect(:inbox_unread, meeting_ics("REQUEST", sequence: sequence))
        detect(:inbox_read, cancellation) unless cancellation_first

        assert_equal status, invitation.reload.status, "SEQUENCE #{sequence}, cancellation first: #{cancellation_first}"
      end
    end
  end

  test "a cancellation of one occurrence leaves the invitation for the series open, and closes the one for that occurrence" do
    %i[inbox_read starred_message].each { |message| mails_messages(message).update!(from_address: "sender@example.com") }
    ics = ->(method, *lines) do
      [ "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Test//Test//EN", "METHOD:#{method}", "BEGIN:VEVENT", "UID:weekly@example.com",
        "DTSTART:20301021T080000Z", "DTEND:20301021T083000Z", "SUMMARY:Weekly", *lines, "END:VEVENT", "END:VCALENDAR", "" ].join("\r\n")
    end
    detect = ->(message, data) { MailInviteDetectorService.new(mails_messages(message), calendar_data: data).detect_and_create_invite }
    series = detect.(:inbox_unread, ics.("REQUEST", "RRULE:FREQ=WEEKLY"))
    moved = detect.(:inbox_read, ics.("REQUEST", "RECURRENCE-ID:20301028T080000Z"))

    cancelled = detect.(:starred_message, ics.("CANCEL", "RECURRENCE-ID;TZID=Europe/Amsterdam:20301028T090000", "STATUS:CANCELLED"))

    assert_equal %w[pending cancelled cancelled], [ series, moved, cancelled ].map { |invite| invite.reload.status }
  end

  test "finds an invitation that came inline instead of as an attachment" do
    ics = <<~ICS
      BEGIN:VCALENDAR
      VERSION:2.0
      PRODID:-//Microsoft Corporation//Outlook 16.0 MIMEDIR//EN
      METHOD:REQUEST
      BEGIN:VEVENT
      UID:inline-1@example.com
      DTSTART:20261002T130000Z
      DTEND:20261002T140000Z
      SUMMARY:Budget review
      END:VEVENT
      END:VCALENDAR
    ICS

    invite = MailInviteDetectorService.new(@message, calendar_data: ics).detect_and_create_invite

    assert_equal [ "inline-1@example.com", "Budget review", "pending" ], [ invite.uid, invite.summary, invite.status ]
  end

  test "a time without a time zone is on the clock of the mailbox's owner" do
    @message.account.tool.owner.update!(timezone: "Amsterdam")
    ics = <<~ICS
      BEGIN:VCALENDAR
      VERSION:2.0
      PRODID:-//Test//Test//EN
      METHOD:REQUEST
      BEGIN:VEVENT
      UID:floating-1@example.com
      DTSTART:20261005T100000
      DTEND:20261005T110000
      SUMMARY:Lunch
      END:VEVENT
      END:VCALENDAR
    ICS

    invite = MailInviteDetectorService.new(@message, calendar_data: ics).detect_and_create_invite

    assert_equal [ Time.utc(2026, 10, 5, 8), Time.utc(2026, 10, 5, 9) ], [ invite.starts_at, invite.ends_at ]
  end

  test "an invitation from Exchange is at the time its Windows time zone says, wherever the owner is" do
    @message.account.tool.owner.update!(timezone: "Eastern Time (US & Canada)")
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
      UID:040000008200E00074C5B7101A82E008
      DTSTART;TZID=W. Europe Standard Time:20261005T100000
      DTEND;TZID=W. Europe Standard Time:20261005T110000
      SUMMARY:Kwartaaloverleg
      END:VEVENT
      END:VCALENDAR
    ICS

    invite = MailInviteDetectorService.new(@message, calendar_data: ics).detect_and_create_invite

    assert_equal [ Time.utc(2026, 10, 5, 8), Time.utc(2026, 10, 5, 9) ], [ invite.starts_at, invite.ends_at ]
  end

  private

  def detect(message, ics, from: "ann@example.com")
    mails_messages(message).update!(from_address: from)
    MailInviteDetectorService.new(mails_messages(message), calendar_data: ics).detect_and_create_invite
  end

  def meeting_ics(method, *lines, sequence: 0)
    [ "BEGIN:VCALENDAR", "VERSION:2.0", "PRODID:-//Test//Test//EN", "METHOD:#{method}", "BEGIN:VEVENT", "UID:meeting@example.com",
      "DTSTAMP:203009#{sequence + 1}0T100000Z", "DTSTART:20301007T080000Z", "DTEND:20301007T083000Z", "SEQUENCE:#{sequence}", "SUMMARY:Review",
      *lines, "END:VEVENT", "END:VCALENDAR", "" ].join("\r\n")
  end
    def attach_ics(ics)
      attachment = @message.attachments.create!(filename: "invite.ics", content_type: "text/calendar", file_size: ics.bytesize)
      attachment.file.attach(io: StringIO.new(ics), filename: "invite.ics", content_type: "text/calendar")
    end
end
