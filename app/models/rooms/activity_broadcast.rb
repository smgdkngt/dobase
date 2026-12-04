# frozen_string_literal: true

module Rooms
  # Throttles keepalive broadcasts per room so steady-state heartbeats don't
  # fan out to every collaborator on SQLite/Solid Cable every 30 seconds.
  class ActivityBroadcast
    REFRESH_INTERVAL = 60.seconds

    @lock = Mutex.new
    @last_sent_at = {}

    class << self
      def record(room_id, at: Time.current)
        @lock.synchronize { @last_sent_at[room_id.to_i] = at }
      end

      # Atomically claims a keepalive slot if at least REFRESH_INTERVAL has passed.
      def claim_refresh(room_id, at: Time.current)
        @lock.synchronize do
          last = @last_sent_at[room_id.to_i]
          if last.nil? || at < last || (at - last) >= REFRESH_INTERVAL
            @last_sent_at[room_id.to_i] = at
            true
          else
            false
          end
        end
      end

      def reset!
        @lock.synchronize { @last_sent_at.clear }
      end
    end
  end
end
