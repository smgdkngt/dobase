# frozen_string_literal: true

class MailInviteDetectorService
  # calendar_data: an invitation that isn't an attachment, like the inline
  # text/calendar part Outlook sends, found while the message was parsed
  def initialize(message, calendar_data: nil)
    @message = message
    @calendar_data = calendar_data
  end

  def detect_and_create_invite
    ics_data = find_calendar_data
    return nil unless ics_data.present?

    # Times without a time zone are the mailbox owner's local time, like those of synced events
    parsed = IcsParserService.new(ics_data, time_zone: @message.account.tool.owner.timezone).parse
    return nil unless parsed[:uid].present?

    create_or_update_invite(parsed)
  end

  private

  def find_calendar_data
    # First, check for text/calendar attachments
    calendar_attachment = @message.attachments.find do |att|
      att.content_type&.start_with?("text/calendar") ||
        att.filename&.end_with?(".ics")
    end

    if calendar_attachment&.file&.attached?
      # Active Storage hands back binary; iCalendar data is UTF-8 (RFC 5545)
      return calendar_attachment.file.download.force_encoding(Encoding::UTF_8).scrub
    end

    @calendar_data.presence
  end

  def create_or_update_invite(parsed)
    invite = @message.calendar_invites.find_or_initialize_by(uid: parsed[:uid])

    # Determine status based on method
    status = case parsed[:method]
    when "CANCEL"
      "cancelled"
    when "REPLY"
      # Keep existing status or set to pending
      invite.status || "pending"
    else
      invite.new_record? ? "pending" : invite.status
    end

    invite.assign_attributes(
      method: parsed[:method],
      summary: parsed[:summary],
      description: parsed[:description],
      location: parsed[:location],
      starts_at: parsed[:starts_at],
      ends_at: parsed[:ends_at],
      all_day: parsed[:all_day],
      organizer_email: parsed[:organizer_email],
      organizer_name: parsed[:organizer_name],
      attendees_json: parsed[:attendees].to_json,
      raw_icalendar: parsed[:raw_icalendar],
      status: status
    )

    invite.save!
    close_earlier_invitations(invite) if invite.cancelled?
    invite
  rescue ActiveRecord::RecordInvalid => e
    Rails.logger.error("Failed to create calendar invite: #{e.message}")
    nil
  end

  # A cancelled event can't be accepted from its earlier invitations anymore. When only an
  # occurrence was cancelled, the series can. Every guest knows an event's UID, so only who
  # sent an invitation, or its organizer, can cancel it.
  def close_earlier_invitations(invite)
    earlier = invite.same_event_invitations.where(status: %w[pending tentative]).includes(:mail_message).select do |other|
      [ other.mail_message.from_address, other.organizer_email ].any? { |address| address.present? && address.casecmp?(@message.from_address.to_s) } &&
        (invite.revision[:occurrence_ids].nil? || invite.about_the_same?(other))
    end
    Calendars::Invite.where(id: earlier).update_all(status: "cancelled")
  end
end
