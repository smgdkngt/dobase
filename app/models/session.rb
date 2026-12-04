# frozen_string_literal: true

class Session < ApplicationRecord
  INACTIVITY_LIMIT = 90.days
  ACTIVITY_PRECISION = 5.minutes

  belongs_to :user
  has_many :push_subscriptions, dependent: :delete_all

  before_create :set_initial_activity

  scope :ordered, -> { order(Arel.sql("COALESCE(last_active_at, created_at) DESC"), created_at: :desc) }
  scope :stale, -> { where("COALESCE(last_active_at, created_at) < ?", INACTIVITY_LIMIT.ago) }

  def self.purge
    stale.delete_all
  end

  def stale?
    (last_active_at || created_at) < INACTIVITY_LIMIT.ago
  end

  def record_activity
    return if last_active_at&.after?(ACTIVITY_PRECISION.ago)

    update_column(:last_active_at, Time.current)
  end

  private

  def set_initial_activity
    self.last_active_at ||= Time.current
  end
end
