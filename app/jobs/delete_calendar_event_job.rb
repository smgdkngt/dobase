# frozen_string_literal: true

class DeleteCalendarEventJob < ApplicationJob
  queue_as :default
  skip_in_demo

  retry_on CaldavSyncService::ConnectionError, wait: :polynomially_longer, attempts: 5

  # The event is gone from Dobase already, so event_data holds what the server needs to find it
  def perform(event_data)
    event_data = event_data.with_indifferent_access
    calendar = Calendars::Calendar.find_by(id: event_data[:calendar_id])
    return unless calendar
    return if event_data[:remote_href].blank? && event_data[:uid].blank?

    event = Calendars::Event.new(calendar: calendar, uid: event_data[:uid], remote_href: event_data[:remote_href], etag: event_data[:etag])
    CaldavSyncService.new(calendar.account).delete_event(event)
  rescue CaldavSyncService::SyncError => e
    Rails.logger.error("Failed to delete event from CalDAV: #{e.message}")
  rescue CaldavSyncService::AuthenticationError => e
    # Trying again gets the same answer, so it shows on the account instead
    Rails.logger.error("Failed to delete event from CalDAV: #{e.message}")
    calendar.account.mark_sync_error!(e.message)
  rescue CaldavSyncService::ConnectionError => e
    Rails.logger.error("Connection error deleting event: #{e.message}")
    raise # Retry
  end
end
