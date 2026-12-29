# frozen_string_literal: true

module Calendars
  class Calendar < ApplicationRecord
    self.table_name = "calendar_calendars"

    belongs_to :account, class_name: "Calendars::Account", foreign_key: "calendar_account_id"
    # A calendar that goes takes its events along without a word (Event)
    around_destroy { |_calendar, removal| ::Event.suppress(&removal) }
    has_many :events, class_name: "Calendars::Event", foreign_key: "calendar_id", dependent: :destroy

    validates :remote_id, presence: true, uniqueness: { scope: :calendar_account_id }, unless: -> { account&.local? }
    validates :name, presence: true

    scope :enabled, -> { where(enabled: true) }
    # Where its server says it is. One without an address waits for a sync to find it there (Account#forget_addresses)
    scope :with_address, -> { where.not(remote_url: [ nil, "" ]) }
    scope :writable, -> { where(read_only: false) }
    scope :by_position, -> { order(position: :asc) }

    before_save :ensure_single_default, if: -> { is_default_changed? && is_default? }
    after_commit :sync_to_caldav, if: :should_sync_to_caldav?

    DEFAULT_COLOR = "#3b82f6"

    def color_hex
      color.presence || DEFAULT_COLOR
    end

    def local?
      account&.local?
    end

    # Whether changing or deleting this event here lasts. In a read-only calendar the server turns it
    # down, and the next sync puts back what it has. An event the server doesn't have, or a calendar
    # that isn't synced (gone from the server, or of one the account was at before), is only here.
    def takes_change_of?(event)
      !read_only? || !enabled? || remote_url.blank? || (event.remote_href.blank? && event.etag.blank?)
    end

    private

    def ensure_single_default
      account&.calendars&.where&.not(id: id)&.update_all(is_default: false)
    end

    def should_sync_to_caldav?
      !local? && remote_url.present? && (saved_change_to_name? || saved_change_to_color?)
    end

    def sync_to_caldav
      SyncCalendarPropertiesJob.perform_later(id)
    end
  end
end
