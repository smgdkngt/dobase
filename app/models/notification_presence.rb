# frozen_string_literal: true

class NotificationPresence
  TTL = 90.seconds

  @lock = Mutex.new
  @connections = Hash.new(0)

  class << self
    def connect(user_id)
      id = user_id.to_i
      @lock.synchronize { @connections[id] += 1 }
      touch(id)
    end

    def touch(user_id)
      Rails.cache.write(cache_key(user_id), true, expires_in: TTL)
    end

    def disconnect(user_id)
      id = user_id.to_i
      remaining = @lock.synchronize do
        next 0 unless @connections.key?(id)

        @connections[id] -= 1
        @connections.delete(id) if @connections[id] <= 0
        @connections[id]
      end
      Rails.cache.delete(cache_key(id)) if remaining <= 0
    end

    def online?(user_id)
      id = user_id.to_i
      @lock.synchronize { @connections[id].positive? } || Rails.cache.exist?(cache_key(id))
    end

    def reset!
      ids = @lock.synchronize do
        keys = @connections.keys
        @connections.clear
        keys
      end
      ids.each { |id| Rails.cache.delete(cache_key(id)) }
    end

    private

    def cache_key(user_id)
      "notification_presence:#{user_id.to_i}"
    end
  end
end
