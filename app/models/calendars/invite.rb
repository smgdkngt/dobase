# frozen_string_literal: true

module Calendars
  class Invite < ApplicationRecord
    self.table_name = "calendar_invites"

    belongs_to :mail_message, class_name: "Mails::Message"
    belongs_to :added_to_calendar, class_name: "Calendars::Calendar", optional: true
    belongs_to :created_event, class_name: "Calendars::Event", optional: true

    validates :uid, presence: true, uniqueness: { scope: :mail_message_id }

    STATUSES = %w[pending accepted declined tentative cancelled].freeze
    METHODS = %w[REQUEST REPLY CANCEL PUBLISH].freeze

    validates :status, inclusion: { in: STATUSES }, allow_nil: true
    validates :method, inclusion: { in: METHODS }, allow_nil: true

    scope :pending, -> { where(status: "pending") }
    scope :accepted, -> { where(status: "accepted") }
    scope :upcoming, -> { where("starts_at > ?", Time.current).order(starts_at: :asc) }

    def duration_display
      return nil unless starts_at && ends_at && ends_at > starts_at

      minutes = ((ends_at - starts_at) / 60).to_i

      if minutes < 60
        "#{minutes} #{"minute".pluralize(minutes)}"
      elsif minutes < 1440
        hours = minutes / 60.0
        hours = hours == hours.to_i ? hours.to_i : hours.round(1)
        "#{hours} #{"hour".pluralize(hours)}"
      else
        days = minutes / 1440.0
        days = days == days.to_i ? days.to_i : days.round(1)
        "#{days} #{"day".pluralize(days)}"
      end
    end

    # All-day invites run from midnight UTC on their first day to midnight UTC after their
    # last (DTEND is exclusive), like all-day events, so their dates are read in UTC
    def first_day
      return nil unless starts_at

      all_day? ? starts_at.utc.to_date : starts_at.to_date
    end

    def last_day
      return nil unless ends_at

      all_day? ? (ends_at.utc - 1.day).to_date : ends_at.to_date
    end

    # An attendee answering the user's own invitation, so there is nothing to accept
    def reply?
      method == "REPLY"
    end

    def accepted?
      status == "accepted"
    end

    def declined?
      status == "declined"
    end

    def pending?
      status == "pending"
    end

    def cancelled?
      status == "cancelled"
    end

    # Invitations for the same event that arrived in the same mailbox
    def same_event_invitations
      self.class.joins(:mail_message)
        .where(uid: uid, mail_messages: { mail_account_id: mail_message.mail_account_id })
        .where.not(id: id)
    end

    # Where it was added, for someone who can open that calendar: a shared mailbox shows an
    # invitation to people who aren't on the calendar it went to
    def calendar_for(user)
      added_to_calendar if user && added_to_calendar&.account&.tool&.accessible_by?(user)
    end

    # For a cancellation: the earlier invitation that was added to a calendar this person can open, if any
    def accepted_invitation(user)
      same_event_invitations.where(status: "accepted").where.not(created_event_id: nil).order(:id).find { |invite| invite.calendar_for(user) }
    end

    # What it is about and how new it is (IcsParserService#revision)
    def revision
      @revision ||= IcsParserService.new(raw_icalendar, time_zone: mail_message.account.tool.owner.timezone).revision
    end

    # Both about the whole event, or about the same occurrence of a series
    def about_the_same?(other)
      mine, theirs = revision[:occurrence_ids], other.revision[:occurrence_ids]
      mine && theirs ? mine.intersect?(theirs) : mine == theirs
    end

    # Whether what this one says about an occurrence is said by an invitation for the series too
    def said_by_series?(series)
      revision[:occurrence_ids].present? && Array(series.revision[:moved_ids]).intersect?(revision[:occurrence_ids])
    end

    # Whether a cancellation is of what an invitation is for. Every guest knows an event's UID, so it has to
    # come from who sent the invitation, its organizer, or someone at the same domain as they are: a
    # colleague who keeps the calendar. At a mail service anyone can join, a domain says nothing.
    def cancels?(invitation)
      senders = [ invitation.mail_message.from_address, invitation.organizer_email ]
      senders.any? { |address| same_sender?(address, mail_message.from_address) } && !older_than?(invitation) &&
        (revision[:occurrence_ids].nil? || about_the_same?(invitation))
    end

    # SEQUENCE goes up with every change that matters; between two of the same the later one written counts
    def older_than?(other)
      return revision[:sequence].to_i < other.revision[:sequence].to_i if revision[:sequence].to_i != other.revision[:sequence].to_i

      written_at, other_written_at = revision[:written_at], other.revision[:written_at]
      written_at.present? && other_written_at.present? && written_at < other_written_at
    end

    def attendees
      return [] if attendees_json.blank?
      JSON.parse(attendees_json)
    rescue JSON::ParserError
      []
    end

    private

    def same_sender?(one, other)
      domain = domain_of(one)
      return false if domain.nil? || domain != domain_of(other)

      !Mails::Provider.open_to_anyone?(domain) || address_in(one) == address_in(other)
    end

    def address_in(text) = text.to_s[/[^<\s:]+@[^@\s>]+/]&.downcase
    def domain_of(address) = address.to_s[/@([^@\s>]+)/, 1]&.downcase
  end
end
