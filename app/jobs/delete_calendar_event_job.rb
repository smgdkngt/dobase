# frozen_string_literal: true

class DeleteCalendarEventJob < ApplicationJob
  queue_as :default
  skip_in_demo

  retry_on CaldavSyncService::ConnectionError, wait: :polynomially_longer, attempts: 5 do |job, error|
    job.show_again
    raise error
  end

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
    show_again
  rescue CaldavSyncService::AuthenticationError => e
    # Trying again gets the same answer, so it shows on the account instead
    Rails.logger.error("Failed to delete event from CalDAV: #{e.message}")
    show_again
    calendar.account.mark_sync_error!(e.message)
  rescue CaldavSyncService::ConnectionError => e
    Rails.logger.error("Connection error deleting event: #{e.message}")
    raise # Retry
  end

  # The server still has the event: the next sync reads the calendar whole, and shows it here again
  def show_again
    event_data = arguments.first.with_indifferent_access
    return unless (calendar = Calendars::Calendar.find_by(id: event_data[:calendar_id]))

    left = Calendars::Event.new(calendar: calendar, remote_href: event_data[:remote_href]).calendar_left
    [ calendar, left ].compact.each { |each| each.update_columns(ctag: nil) }
  end
end
