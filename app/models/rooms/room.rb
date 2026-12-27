# frozen_string_literal: true

module Rooms
  class Room < ApplicationRecord
    self.table_name = "rooms"

    # A token is only for coming in: LiveKit hands whoever is in the call newer ones
    # itself, which the client keeps for when its connection drops.
    TOKEN_LIFETIME = 10.minutes
    # When every token from before someone lost access has run out, with room for clocks that differ
    CHECK_AGAIN_AFTER = TOKEN_LIFETIME + 2.minutes

    belongs_to :tool
    has_many :participants, class_name: "Rooms::Participant", dependent: :delete_all

    validates :tool_id, uniqueness: { message: ->(_object, _data) { Translation.translate("already has a room") } }

    # A room only goes along with its tool
    after_destroy_commit :end_call

    def self.livekit_configured?
      ENV["LIVEKIT_URL"].present? && ENV["LIVEKIT_API_KEY"].present? && ENV["LIVEKIT_API_SECRET"].present?
    end

    # LIVEKIT_ROOM_PREFIX keeps apart the rooms of apps sharing one LiveKit server,
    # like a demo next to the real thing
    def self.livekit_room_name(tool_id)
      "#{ENV["LIVEKIT_ROOM_PREFIX"]}room-#{tool_id}"
    end

    def active_participants(at: Time.current)
      participants.active(at: at).includes(:user).order(:created_at, :id)
    end

    def active_users(at: Time.current)
      active_participants(at: at).map(&:user).uniq
    end

    def active_call?(at: Time.current)
      participants.active(at: at).exists?
    end

    def record_participant!(user, nonce: SecureRandom.uuid, at: Time.current)
      stale_changed = prune_stale_participants!(at: at)
      was_active = participants.active(at: at).where(user_id: user.id).exists?
      Rooms::Participant.upsert(
        { room_id: id, user_id: user.id, nonce: nonce, last_seen_at: at, created_at: at, updated_at: at },
        unique_by: %i[room_id user_id nonce],
        update_only: %i[last_seen_at updated_at]
      )
      !was_active || stale_changed
    end

    def touch_participant!(user, nonce:, at: Time.current)
      participants.where(user_id: user.id, nonce: nonce).update_all(last_seen_at: at, updated_at: at) > 0
    end

    def remove_participant!(user, nonce:, at: Time.current)
      deleted = participants.where(user_id: user.id, nonce: nonce).delete_all
      stale_changed = prune_stale_participants!(at: at)
      return true if stale_changed
      return false if deleted.zero?

      !participants.active(at: at).where(user_id: user.id).exists?
    end

    def prune_stale_participants!(at: Time.current)
      stale_user_ids = participants.stale(at: at).distinct.pluck(:user_id)
      return false if stale_user_ids.empty?

      participants.stale(at: at).delete_all
      remaining_active_ids = participants.active(at: at).where(user_id: stale_user_ids).distinct.pluck(:user_id)
      (stale_user_ids - remaining_active_ids).any?
    end

    def livekit_room_name = self.class.livekit_room_name(tool_id)

    # Someone who may no longer open the tool leaves the call. Once more when the tokens
    # given out before that have run out: until then one of those still lets them in. Who
    # came back with one is looked for again (EndAccessJob).
    def remove_from_call(user)
      EndAccessJob.perform_later(tool_id, user.id)
      EndAccessJob.check_again(tool_id, user.id)
    end

    # The tool is gone or in the trash: everyone leaves the call
    def end_call
      EndAccessJob.perform_later(tool_id)
      EndAccessJob.check_again(tool_id, nil)
    end

    def generate_token_for(user)
      token = LiveKit::AccessToken.new(
        api_key: ENV["LIVEKIT_API_KEY"],
        api_secret: ENV["LIVEKIT_API_SECRET"],
        identity: user.id.to_s,
        name: user.name,
        ttl: TOKEN_LIFETIME.to_i
      )
      token.add_grant(LiveKit::VideoGrant.new(roomJoin: true, room: livekit_room_name))
      token.to_jwt
    end
  end
end
