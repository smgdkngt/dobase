# frozen_string_literal: true

# Since when an event has a change made here that its server doesn't have yet (PushEventJob), so a sync
# leaves it alone. Without a ctag every calendar is read whole once more: one that was new here could
# have stayed empty, and a change made while a sync ran could have been missed. What an empty one
# brings is no news (CaldavSyncService#sync_calendar).
class AddUnsentSinceToCalendarEvents < ActiveRecord::Migration[8.1]
  def up
    add_column :calendar_events, :unsent_since, :datetime
    execute "UPDATE calendar_calendars SET ctag = NULL"
    execute "UPDATE calendar_calendars SET synced_at = NULL WHERE id NOT IN (SELECT calendar_id FROM calendar_events)"
  end

  # Not remove_column: SQLite makes the table anew for that, which deletes what refers to it
  def down
    execute "ALTER TABLE calendar_events DROP COLUMN unsent_since"
  end
end
