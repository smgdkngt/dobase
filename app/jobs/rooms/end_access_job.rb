# frozen_string_literal: true

module Rooms
  # Asks LiveKit to take someone who may no longer open a room's tool out of its call,
  # or, without a user, everyone when the tool itself went (Rooms::Room#remove_from_call,
  # #end_call). A job, so a video server that can't be reached holds up nothing: it is
  # tried a few times and then only logged.
  class EndAccessJob < ApplicationJob
    queue_as :default

    TIMEOUT = 5.seconds

    retry_on Faraday::Error, LiveKit::ServerError, wait: :polynomially_longer, attempts: 3 do |job, error|
      Rails.logger.warn("Couldn't end access to the call of tool #{job.arguments.first}: #{error.class}: #{error.message}")
      look_again(*job.arguments)
    end

    # A day of looking: an old LiveKit says it ended a call that isn't there, again and again
    MOST_LOOKS = 120

    def self.check_again(tool_id, user_id, look: 1)
      set(wait: Room::CHECK_AGAIN_AFTER).perform_later(tool_id, user_id, again: look)
    end

    # After a look that found someone, or that the video server didn't answer
    def self.look_again(tool_id, user_id = nil, again: nil)
      return unless again
      return check_again(tool_id, user_id, look: again + 1) if again < MOST_LOOKS

      Rails.logger.warn("Stopped looking whether someone came back into the call of tool #{tool_id}")
    end

    # `again`: not the first look, with its number. Someone found then came back in with a
    # token from before, and was given newer ones there, so there is another look once those
    # have run out.
    def perform(tool_id, user_id = nil, again: nil)
      return unless Room.livekit_configured?
      # Taken out of the trash or let in again since this was queued
      return if access?(tool_id, user_id)

      room_name = Room.livekit_room_name(tool_id)
      if user_id
        client.remove_participant(room: room_name, identity: user_id.to_s)
      else
        client.delete_room(room: room_name)
      end
      self.class.look_again(tool_id, user_id, again: again)
    rescue LiveKit::ServerError => e
      # Nobody there to remove
      raise unless e.code == "not_found"
    end

    private

    def access?(tool_id, user_id)
      tool = Tool.active.find_by(id: tool_id)
      return tool.present? unless tool && user_id

      user = User.active.find_by(id: user_id)
      user.present? && tool.accessible_by?(user)
    end

    # A connection of our own, because the gem's waits ten seconds
    def client
      connection = LiveKit::Failover.connection(ENV["LIVEKIT_URL"], false)
      connection.options.timeout = TIMEOUT.to_i

      LiveKit::RoomServiceClient.new(nil, connection: connection,
        api_key: ENV["LIVEKIT_API_KEY"], api_secret: ENV["LIVEKIT_API_SECRET"])
    end
  end
end
