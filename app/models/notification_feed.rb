# frozen_string_literal: true

# The notifications list as the bell shows it: each notification with who did
# it and what they said, and a busy chat folded into one line.
#
# Five messages in the same chat are one thing to catch up on, not five, so
# chat messages are grouped per chat: "Marcus and Priya sent 5 messages in Team
# Chat". The unread ones are one line and the read ones another, so a chat you
# have read never hides what you haven't, and ten old messages never push the
# rest out of sight. Everything else stays one line each. The JSON API keeps the
# plain list; this is only how the page reads it.
#
# `unread_first: true` (the bell) puts what you haven't seen above what you have.
class NotificationFeed
  # Who did it, by the parameter each notifier names them with
  ACTOR_PARAMS = %i[sender commenter mentioner assigner mover creator uploader completer invited_by respondent deleted_by].freeze
  EXCERPT_LENGTH = 120

  Entry = Data.define(:notifications, :actors, :tool, :url, :icon, :message, :excerpt, :created_at) do
    def unread? = notifications.any?(&:unread?)
    def ids = notifications.map(&:id)
    def actor = actors.first
    def grouped? = notifications.size > 1
  end

  def initialize(notifications, unread_first: false)
    @notifications = notifications.to_a
    @unread_first = unread_first
  end

  def entries
    grouped = @notifications.select { |n| foldable?(n) }.group_by { |n| fold_key(n) }
    seen_groups = Set.new

    list = @notifications.filter_map do |notification|
      next if spent_invitation?(notification)

      if foldable?(notification)
        key = fold_key(notification)
        next if seen_groups.include?(key)

        seen_groups << key
        group = grouped[key]
        group.size > 1 ? chat_group(group) : single(notification)
      else
        single(notification)
      end
    end

    @unread_first ? list.partition(&:unread?).flatten : list
  end

  private

  def single(notification)
    Entry.new(
      notifications: [ notification ],
      actors: [ actor_of(notification) ].compact,
      tool: params(notification)[:tool],
      url: notification.url,
      icon: notification.icon_name,
      message: notification.message,
      excerpt: excerpt_of(notification),
      created_at: notification.created_at
    )
  end

  def chat_group(notifications)
    actors = notifications.filter_map { |n| actor_of(n) }.uniq
    tool = params(notifications.first)[:tool]
    names = notifications.filter_map { |n| agent_byline(n) || actor_of(n)&.first_name }.uniq
    who = names.size <= 2 ? names.to_sentence : Translation.translate("%{names} and %{count} more", names: names.first(2).join(Translation.translate(", ")), count: names.size - 2)

    Entry.new(
      notifications: notifications,
      actors: actors,
      tool: tool,
      # The first of them, so the chat opens where there is something to catch up on
      url: notifications.last.url,
      icon: notifications.first.icon_name,
      message: Translation.translate("%{who} sent %{count} messages in %{chat}", who: who, count: notifications.size, chat: tool&.name || Translation.translate("a chat")),
      excerpt: excerpt_of(notifications.first),
      created_at: notifications.first.created_at
    )
  end

  def chat_message?(notification)
    notification.event&.type == "ChatMessageNotifier"
  end

  def spent_invitation?(notification)
    return false unless notification.event&.type == "ToolInvitationNotifier"

    event_params = params(notification)
    tool_ids = Array(event_params[:tool_ids]).map(&:to_i)
    if tool_ids.any?
      recipient_email = notification.recipient.try(:email_address)
      return true if recipient_email.blank?

      !Invitation.active.where(email: recipient_email, tool_id: tool_ids).exists?
    else
      invitation = event_params[:invitation]
      invitation.nil? || !invitation.acceptable?
    end
  end

  # A message in a chat that's still there. Without the chat there is nothing to
  # say they have in common, so those stay a line each.
  def foldable?(notification)
    chat_message?(notification) && params(notification)[:tool].present?
  end

  # One line per chat for what is unread, and one for what was read
  def fold_key(notification)
    [ params(notification)[:tool].id, notification.unread? ]
  end

  def params(notification)
    notification.event&.params || {}
  end

  # An agent posts on its owner's behalf, so their face would say they wrote it
  def actor_of(notification)
    return if agent_byline(notification)

    ACTOR_PARAMS.lazy.map { |key| params(notification)[key] }.find { |value| value.is_a?(User) }
  end

  # "Claude for Sem", when an agent posted it
  def agent_byline(notification)
    record = record_of(notification)
    params(notification)[:byline].presence || (record.byline if record.try(:agent?))
  end

  # The chat message or the comment it's about, if any
  def record_of(notification)
    params(notification)[:message] || params(notification)[:comment]
  end

  # What was said, when there's something to quote: the chat message or the comment
  def excerpt_of(notification)
    record = record_of(notification)
    text = record.try(:body)&.to_plain_text.to_s.squish
    text.truncate(EXCERPT_LENGTH).presence
  rescue StandardError
    nil
  end
end
