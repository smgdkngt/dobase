# frozen_string_literal: true

class Collaborator < ApplicationRecord
  ROLES = %w[owner collaborator].freeze
  MAIL_VIEWS = %w[list board].freeze

  belongs_to :tool
  belongs_to :user

  validates :role, presence: true, inclusion: { in: ROLES }
  validates :mail_view, inclusion: { in: MAIL_VIEWS }, allow_nil: true
  validates :user_id, uniqueness: { scope: :tool_id, message: ->(_object, _data) { Translation.translate("is already a collaborator") } }

  before_create :place_last_in_sidebar

  after_update :hand_over_tool, if: -> { saved_change_to_role?(from: "owner", to: "collaborator") }
  after_destroy :delete_tool_notifications
  after_destroy :unassign_tool_work
  after_destroy :hand_over_tool
  after_destroy_commit :reconnect_their_pages
  after_destroy_commit :remove_from_call

  scope :owners, -> { where(role: "owner") }
  scope :muted, -> { where.not(muted_at: nil) }
  scope :unmuted, -> { where(muted_at: nil) }

  NEWS_COUNTED_FROM = Time.utc(2026, 12, 8)

  def self.news_counted_from(user, tool_ids)
    where(user:, tool_id: tool_ids).pluck(:tool_id, :created_at).to_h { |tool_id, joined| [ tool_id, [ joined, NEWS_COUNTED_FROM ].max ] }
  end

  def muted? = muted_at.present?

  def mute!
    update!(muted_at: Time.current)
  end

  def unmute!
    update!(muted_at: nil)
  end

  def touch_last_seen!
    update_column(:last_seen_at, Time.current)
  end

  def remember_mail_view!(view)
    return unless view.in?(MAIL_VIEWS)
    return if view == "list" && mail_view.nil?

    update_column(:mail_view, view) if mail_view != view
  end

  private

  # The sidebar order is per person, so a tool you gain access to lands at the
  # bottom of your own sidebar and leaves everybody else's alone.
  def place_last_in_sidebar
    self.sidebar_position = (user.collaborations.maximum(:sidebar_position) || -1) + 1
  end

  # tools.owner_id names the account a tool falls to when it is deleted. Someone
  # who leaves or is removed shouldn't take the tool down with them later, so
  # hand it to whoever still owns it.
  def hand_over_tool
    return if destroyed_by_association || tool.owner_id != user_id

    successor = tool.collaborators.owners.where.not(user_id: user_id).order(:created_at, :id).first
    tool.update_column(:owner_id, successor.user_id) if successor
  end

  # Someone who leaves or is removed can't open what they were assigned, can't be
  # picked from the assignee menus any more and doesn't show up in the assignee
  # filter, so their name would sit on todos and cards nobody can hand on. Give
  # that work back to the tool.
  def unassign_tool_work
    Todos::Item.joins(:list)
      .where(todo_lists: { tool_id: tool_id }, assigned_user_id: user_id)
      .update_all(assigned_user_id: nil)

    Boards::Card.joins(column: :board)
      .where(boards: { tool_id: tool_id }, assigned_user_id: user_id)
      .update_all(assigned_user_id: nil)
  end

  # A channel asks whether someone may open the tool when they subscribe, not with
  # every message: a page left open by someone who leaves or is removed would keep
  # hearing the tool (a chat's messages, who is in it). Their pages' connections are
  # closed and open again by themselves, and every subscription is asked anew. Also
  # when their account goes (its tools shared with others stay), not when the tool
  # itself goes: nothing is said in it after that.
  def reconnect_their_pages
    return if destroyed_by_association&.active_record == Tool

    ActionCable.server.remote_connections.where(current_user: user, access_token: nil).disconnect(reconnect: true)
  end

  # A video call runs over a connection to LiveKit, which goes on until LiveKit is told.
  # When the tool itself goes, its room ends the call for everyone.
  def remove_from_call
    return if destroyed_by_association&.active_record == Tool

    tool.room&.remove_from_call(user)
  end

  # Notifications render the tool's current card, todo and file names, so
  # someone who leaves or is removed would keep seeing them. Clear theirs out.
  def delete_tool_notifications
    user.notifications.where(event: tool.notification_events).delete_all
  end
end
