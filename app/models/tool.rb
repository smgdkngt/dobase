# frozen_string_literal: true

class Tool < ApplicationRecord
  belongs_to :tool_type
  belongs_to :owner, class_name: "User"
  # A tool that goes takes its cards along without an event each: nobody is on it
  # any more to hear. Before the associations, whose removal this is around.
  around_destroy { |_tool, removal| Event.suppress(&removal) }
  has_many :collaborators, dependent: :destroy
  has_many :users, through: :collaborators
  has_many :invitations, dependent: :destroy
  has_one :mail_account, class_name: "Mails::Account", dependent: :destroy
  has_one :calendar_account, class_name: "Calendars::Account", dependent: :destroy
  has_one :board, class_name: "Boards::Board", dependent: :destroy
  has_one :chat, class_name: "Chats::Chat", dependent: :destroy
  has_many :sidebar_memberships, class_name: "Sidebar::Membership", dependent: :destroy
  has_many :file_folders, class_name: "Files::Folder", dependent: :destroy
  has_many :file_items, class_name: "Files::Item", dependent: :destroy
  has_many :documents, class_name: "Docs::Document", dependent: :destroy
  has_one :room, class_name: "Rooms::Room", dependent: :destroy
  has_many :todo_lists, class_name: "Todos::List", dependent: :destroy

  validates :name, presence: true

  scope :active, -> { where(deleted_at: nil) }
  scope :deleted, -> { where.not(deleted_at: nil) }
  scope :recently_deleted, -> { deleted.order(deleted_at: :desc, id: :desc) }

  def active? = deleted_at.nil?
  def deleted? = deleted_at.present?

  def soft_delete!(at: Time.current)
    return if deleted?

    update!(deleted_at: at)
  end

  def restore!
    return unless deleted?

    update!(deleted_at: nil)
  end

  before_destroy :cleanup_notifications
  # Nobody can open a tool in the trash, so nobody stays in its call
  after_update_commit -> { room&.end_call }, if: -> { saved_change_to_deleted_at? && deleted? }

  after_create :add_creator_as_owner
  after_create :create_default_board, if: :boards_tool?
  after_create :create_default_chat, if: :chat_tool?
  after_create :create_default_room, if: :room_tool?
  after_create :create_default_todo_list, if: :todos_tool?

  def owned_by?(user)
    collaborators.exists?(user_id: user.id, role: "owner")
  end

  def accessible_by?(user)
    collaborators.exists?(user_id: user.id)
  end

  def muted_by?(user)
    collaborators.muted.exists?(user_id: user.id)
  end

  # Users who currently want notifications from this tool. Excludes anyone
  # who has muted the tool. Used by notifier call sites.
  def notifiable_users
    User.joins(:collaborations).where(collaborations: { tool_id: id, muted_at: nil })
  end

  # Notification events about this tool. Every notifier passes the tool as a param.
  def notification_events
    Noticed::Event.where("json_extract(noticed_events.params, '$.tool._aj_globalid') = ?", to_global_id.to_s)
  end

  # Something in this tool changed. Every page that has the tool open hears it on the
  # stream it already listens to for who is here (PresenceChannel), and draws itself
  # again (live_controller.js). Only that it changed is said, never what: the page
  # asks for itself, and gets what its reader may see. `by` is the request that did
  # it, which the page that sent it knows as its own.
  #
  # A page that is drawn but doesn't listen yet hears nothing of it. For that page the
  # change leaves a mark too, before it is said: the page is drawn with the mark of that
  # moment and names it once it listens (PresenceChannel#announce).
  def announce_change(by: nil, leave_mark: true)
    mark_change if leave_mark
    PresenceChannel.broadcast_to(self, { type: "changed", tool_id: id, by: by }.compact)
  end

  # Which change was the last one, "" when none is known. Solid Cache answers a second
  # read in the same request from memory: within with_local_cache it looks again.
  def change_mark
    cache = Rails.cache
    read = -> { cache.read(change_mark_key).to_s }
    cache.respond_to?(:with_local_cache) ? cache.with_local_cache(&read) : read.call
  end

  def mark_change
    SecureRandom.hex(8).tap { |mark| Rails.cache.write(change_mark_key, mark, expires_in: 1.day) }
  end

  # Whether something changed since a page was drawn with this mark. One that is
  # forgotten by now says nothing.
  def changed_since?(mark)
    change_mark.then { |last| last.present? && last != mark }
  end

  # Matches emoji at the start of the name (including compound emoji with ZWJ, skin tones, variation selectors)
  LEADING_EMOJI_REGEX = /\A(\p{Extended_Pictographic}[\u{FE0F}\u{200D}\p{Extended_Pictographic}\p{Emoji_Modifier}\p{Emoji_Component}]*)\s*/

  def emoji_icon
    match = name&.match(LEADING_EMOJI_REGEX)
    match&.[](1)
  end

  def display_name
    emoji_icon ? name.sub(LEADING_EMOJI_REGEX, "") : name
  end

  def display_icon
    emoji_icon ? nil : tool_type.icon
  end

  def deletion_confirmation(by:)
    parts = deletion_content_parts
    others_count = collaborators.where.not(user_id: by.id).count
    parts << n_("shared with %{count} person", "shared with %{count} people", others_count) if others_count.positive?

    if parts.any?
      _("Delete %{name} (%{details})? You can restore it from Trash within 30 days.", name: name, details: parts.join(_(", ")))
    else
      _("Delete %{name}? You can restore it from Trash within 30 days.", name: name)
    end
  end

  def self.notify_deleted(tool_id:, tool_name:, recipients:, deleted_by: nil, deleted_by_name: nil)
    return if recipients.empty?

    actor_name = deleted_by&.name || deleted_by_name
    ToolDeletedNotifier.with(tool_name: tool_name, deleted_by: deleted_by, deleted_by_name: actor_name).deliver(recipients)

    recipients.each do |recipient|
      recipient.prune_notifications!
      locale = Translation.supported(recipient.try(:locale)) || I18n.default_locale
      message = I18n.with_locale(locale) do
        Translation.translate("%{person} deleted %{tool}", person: actor_name || Translation.translate("Someone"), tool: tool_name)
      end
      ActionCable.server.broadcast("notifications:#{recipient.id}", { type: "tool_deleted", tool_id: tool_id, tool_name: tool_name, message: message })
    end
  end

  # Returns a Set of tool IDs that have activity since the user last visited.
  # Skips mail (has its own unread badge) and room (no async content).
  def self.unread_tool_ids_for(user)
    collabs = Collaborator.where(user_id: user.id, muted_at: nil).pluck(:tool_id, :last_seen_at).to_h
    tool_ids = collabs.keys
    return Set.new if tool_ids.empty?

    # Exclude mail and room tools
    skip_slugs = %w[mail room]
    candidate_ids = Tool.active.where(id: tool_ids).joins(:tool_type).where.not(tool_types: { slug: skip_slugs }).pluck(:id)
    return Set.new if candidate_ids.empty?

    unread = Set.new

    # Chat messages. Your own count as read the moment you send them, your agent's don't.
    Chats::Chat.where(tool_id: candidate_ids)
      .joins(:messages)
      .merge(Chats::Message.not_written_by(user))
      .group(:tool_id)
      .maximum("chat_messages.created_at")
      .each do |tid, max_at|
        ts = collabs[tid]
        unread << tid if max_at && (ts.nil? || max_at > ts)
      end

    # Board cards (cards → columns → boards)
    Boards::Board.where(tool_id: candidate_ids)
      .joins(columns: :cards)
      .where("cards.created_by_id IS NULL OR cards.created_by_id != ?", user.id)
      .group("boards.tool_id")
      .maximum("cards.created_at")
      .each do |tid, max_at|
        ts = collabs[tid]
        unread << tid if max_at && (ts.nil? || max_at > ts)
      end

    # Documents key off updated_at, so the person who counts is whoever edited
    # last, falling back to whoever wrote the document.
    Docs::Document.active.where(tool_id: candidate_ids)
      .where("COALESCE(documents.updated_by_id, documents.created_by_id) IS NULL OR COALESCE(documents.updated_by_id, documents.created_by_id) != ?", user.id)
      .group(:tool_id)
      .maximum(:updated_at)
      .each do |tid, max_at|
        ts = collabs[tid]
        unread << tid if max_at && (ts.nil? || max_at > ts)
      end

    # Files. What you upload yourself counts as read the moment it lands.
    Files::Item.active.where(tool_id: candidate_ids)
      .where("file_items.created_by_id IS NULL OR file_items.created_by_id != ?", user.id)
      .group(:tool_id)
      .maximum(:created_at)
      .each do |tid, max_at|
        ts = collabs[tid]
        unread << tid if max_at && (ts.nil? || max_at > ts)
      end

    # Todo items. These key off updated_at, so the person who counts is whoever
    # touched the item last, falling back to whoever wrote it.
    Todos::Item.joins(:list)
      .where(todo_lists: { tool_id: candidate_ids })
      .where("COALESCE(todo_items.updated_by_id, todo_items.created_by_id) IS NULL OR COALESCE(todo_items.updated_by_id, todo_items.created_by_id) != ?", user.id)
      .group("todo_lists.tool_id")
      .maximum("todo_items.updated_at")
      .each do |tid, max_at|
        ts = collabs[tid]
        unread << tid if max_at && (ts.nil? || max_at > ts)
      end

    # Calendar events (events → calendars via calendar_id → accounts via
    # calendar_account_id). A change that came back from the server clears the
    # author, so it counts as activity whoever wrote the event here.
    Calendars::Event
      .joins(calendar: :account)
      .where(calendar_accounts: { tool_id: candidate_ids })
      .where("COALESCE(calendar_events.updated_by_id, calendar_events.created_by_id) IS NULL OR COALESCE(calendar_events.updated_by_id, calendar_events.created_by_id) != ?", user.id)
      .group("calendar_accounts.tool_id")
      .maximum("calendar_events.updated_at")
      .each do |tid, max_at|
        ts = collabs[tid]
        unread << tid if max_at && (ts.nil? || max_at > ts)
      end

    unread
  end

  def self.in_call_tool_ids_for(user, at: Time.current)
    active.joins(:collaborators, room: :participants)
      .where(collaborators: { user_id: user.id, muted_at: nil })
      .where.not(room_participants: { user_id: user.id })
      .merge(Rooms::Participant.active(at: at))
      .distinct
      .pluck(:id)
      .to_set
  end

  private

  def change_mark_key
    "tool-change/#{id}"
  end

  def deletion_content_parts
    parts = []
    case tool_type.slug
    when "boards"
      count = board&.cards&.count.to_i
      parts << n_("%{count} card", "%{count} cards", count) if count.positive?
    when "todos"
      count = Todos::Item.joins(:list).where(todo_lists: { tool_id: id }).count
      parts << n_("%{count} todo", "%{count} todos", count) if count.positive?
    when "files"
      files_count = file_items.count
      folders_count = file_folders.count
      parts << n_("%{count} file", "%{count} files", files_count) if files_count.positive?
      parts << n_("%{count} folder", "%{count} folders", folders_count) if folders_count.positive?
    when "docs"
      count = documents.count
      parts << n_("%{count} document", "%{count} documents", count) if count.positive?
    when "chat"
      count = chat&.messages&.count.to_i
      parts << n_("%{count} message", "%{count} messages", count) if count.positive?
    when "calendar"
      count = calendar_account&.events&.count.to_i
      parts << n_("%{count} event", "%{count} events", count) if count.positive?
    when "mail"
      count = mail_account&.messages&.count.to_i
      parts << n_("%{count} email", "%{count} emails", count) if count.positive?
    end
    parts
  end

  def boards_tool?
    tool_type.slug == "boards"
  end

  def chat_tool?
    tool_type.slug == "chat"
  end

  def room_tool?
    tool_type.slug == "room"
  end

  def todos_tool?
    tool_type.slug == "todos"
  end

  def cleanup_notifications
    event_ids = notification_events.pluck(:id)
    return if event_ids.empty?

    Noticed::Notification.where(event_id: event_ids).delete_all
    Noticed::Event.where(id: event_ids).delete_all
  end

  def add_creator_as_owner
    collaborators.create!(user: owner, role: "owner")
  end

  def create_default_board
    Boards::Board.create_default_for(self)
  end

  def create_default_chat
    Chats::Chat.create!(tool: self)
  end

  def create_default_room
    Rooms::Room.create!(tool: self)
  end

  def create_default_todo_list
    Todos::List.create_default_for(self)
  end
end
