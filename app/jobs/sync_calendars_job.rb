# frozen_string_literal: true

class SyncCalendarsJob < ApplicationJob
  queue_as :default
  skip_in_demo

  # Recurring syncs don't look for new calendars (a few requests every 15 minutes for
  # something that rarely changes), unless none has an address yet. A sync someone
  # asked for, or a newly connected account, does.
  def perform(calendar_account_id, discover: false)
    account = Calendars::Account.find_by(id: calendar_account_id)
    return unless account

    before = shown(account)
    account.mark_syncing!

    service = CaldavSyncService.new(account)
    service.discover_calendars if discover || account.calendars.with_address.none?
    service.sync_all_calendars

    account.mark_synced!
  rescue CaldavSyncService::AuthenticationError => e
    Rails.logger.error("Calendar sync authentication failed for account #{calendar_account_id}: #{e.message}")
    account.mark_sync_error!(e.message)
  rescue CaldavSyncService::ConnectionError => e
    Rails.logger.error("Calendar sync connection failed for account #{calendar_account_id}: #{e.message}")
    account.mark_sync_error!("Connection failed: #{e.message}")
  rescue CaldavSyncService::SyncError => e
    Rails.logger.error("Calendar sync failed for account #{calendar_account_id}: #{e.message}")
    account.mark_sync_error!(e.message)
  rescue StandardError => e
    Rails.logger.error("Calendar sync unexpected error for account #{calendar_account_id}: #{e.message}")
    account.mark_sync_error!("Unexpected error: #{e.message}")
  ensure
    # The pages that have the calendar open draw it again when the sync brought
    # something they show (Tool#announce_change), also when it stopped halfway
    account.tool.announce_change if before && shown(account) != before
  end

  private
    # What a calendar's page shows of an account: its calendars and their events, and that
    # the last sync went wrong
    def shown(account)
      [ account.calendars.order(:id).pluck(:id, :name, :color, :enabled), account.events.count, account.events.maximum(:updated_at),
        account.sync_error, account.sync_stopped? ]
    end
end
