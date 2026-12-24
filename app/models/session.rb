# frozen_string_literal: true

class Session < ApplicationRecord
  INACTIVITY_LIMIT = 90.days
  ACTIVITY_PRECISION = 5.minutes

  belongs_to :user
  has_many :push_subscriptions, dependent: :delete_all

  before_create :set_initial_activity
  after_destroy_commit :reconnect_pages

  scope :ordered, -> { order(Arel.sql("COALESCE(last_active_at, created_at) DESC"), created_at: :desc) }
  scope :stale, -> { where("COALESCE(last_active_at, created_at) < ?", INACTIVITY_LIMIT.ago) }

  def self.purge
    stale.find_each(&:destroy)
  end

  def stale?
    (last_active_at || created_at) < INACTIVITY_LIMIT.ago
  end

  def record_activity
    return if last_active_at&.after?(ACTIVITY_PRECISION.ago)

    update_column(:last_active_at, Time.current)
  end

  private

  # A page's connection asks for the session when it opens, not with every message: one
  # that was open when its session ended would keep hearing everything, and could go on
  # subscribing. All of this person's pages are closed and open again by themselves,
  # but for those of this session, which are turned away.
  def reconnect_pages
    ActionCable.server.remote_connections.where(current_user: user, access_token: nil).disconnect(reconnect: true)
  end

  def set_initial_activity
    self.last_active_at ||= Time.current
  end
end
