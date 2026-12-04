# frozen_string_literal: true

module Boards
  class Activity < ApplicationRecord
    self.table_name = "card_activities"

    KINDS = %w[created moved archived unarchived assigned unassigned].freeze
    LIMIT = 100

    belongs_to :card, class_name: "Boards::Card"
    belongs_to :user, optional: true

    validates :kind, inclusion: { in: KINDS }

    scope :recent, ->(limit = LIMIT) { order(created_at: :desc, id: :desc).limit(limit) }
  end
end
