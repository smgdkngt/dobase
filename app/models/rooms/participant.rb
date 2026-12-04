# frozen_string_literal: true

module Rooms
  class Participant < ApplicationRecord
    self.table_name = "room_participants"

    STALE_AFTER = 120.seconds
    MAX_NONCE_LENGTH = 64

    belongs_to :room, class_name: "Rooms::Room"
    belongs_to :user

    validates :nonce, presence: true, length: { maximum: MAX_NONCE_LENGTH },
      uniqueness: { scope: %i[room_id user_id] }
    validates :last_seen_at, presence: true

    scope :active, ->(at: Time.current) { where(last_seen_at: (at - STALE_AFTER)..) }
    scope :stale, ->(at: Time.current) { where(last_seen_at: ...(at - STALE_AFTER)) }
  end
end
