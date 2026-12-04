# frozen_string_literal: true

module Tools
  module Rooms
    # Tracks active call participants in `room_participants` and broadcasts
    # lightweight presence signals so collaborators' sidebars and pre-join
    # screens reflect who is in a call. Deliberately separate from the Noticed
    # notification system — this isn't a notification (nothing to read, no
    # bell, no email), just a live "someone is here" ping. See
    # NotificationChannel / notifications_controller.js (`type: "room_activity"`)
    # and PresenceChannel (`type: "room_participants"`).
    class ActivitiesController < ApplicationController
      include ToolScoped
      wrap_parameters false
      announces_no_change :create, :update, :destroy

      # POST /tools/:tool_id/room/activity — the current user joined the call
      def create
        nonce = nonce_param
        return head :unprocessable_entity unless nonce

        room = @tool.room
        now = Time.current
        changed = room.record_participant!(current_user, nonce: nonce, at: now)
        broadcast_activity(room, at: now) if changed
        head :no_content
      end

      # PATCH /tools/:tool_id/room/activity — heartbeat while in the call.
      # Touches last_seen_at for this call's nonce only; ignores heartbeats for
      # a nonce whose row is gone. Broadcasts only when stale rows drop someone
      # out, or at most once a minute to keep sidebar and pre-join marks fresh.
      def update
        nonce = nonce_param
        return head :unprocessable_entity unless nonce

        room = @tool.room
        now = Time.current
        return head :no_content unless room.touch_participant!(current_user, nonce: nonce, at: now)

        if room.prune_stale_participants!(at: now)
          broadcast_activity(room, at: now)
        elsif ::Rooms::ActivityBroadcast.claim_refresh(room.id, at: now)
          broadcast_activity(room, at: now, keepalive: true)
        end
        head :no_content
      end

      # DELETE /tools/:tool_id/room/activity — the current user left the call
      def destroy
        nonce = nonce_param
        return head :unprocessable_entity unless nonce

        room = @tool.room
        now = Time.current
        changed = room.remove_participant!(current_user, nonce: nonce, at: now)
        broadcast_activity(room, at: now) if changed
        head :no_content
      end

      private

      def nonce_param
        value = params[:nonce].to_s.strip
        value if value.present? && value.length <= ::Rooms::Participant::MAX_NONCE_LENGTH
      end

      def broadcast_activity(room, at: Time.current, keepalive: false)
        ::Rooms::ActivityBroadcast.record(room.id, at: at) unless keepalive
        users = room.active_users(at: at)

        @tool.notifiable_users.find_each do |user|
          other_active = users.any? { |participant| participant.id != user.id }
          next if user.id == current_user.id && !other_active
          next if keepalive && !other_active

          ActionCable.server.broadcast("notifications:#{user.id}", {
            type: "room_activity",
            tool_id: @tool.id,
            active: other_active
          })
        end

        PresenceChannel.broadcast_to(@tool, {
          type: "room_participants",
          tool_id: @tool.id,
          participants: users.map { |user| PresenceChannel.person(user).merge(first_name: user.first_name) }
        })
      end
    end
  end
end
