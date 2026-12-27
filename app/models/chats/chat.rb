# frozen_string_literal: true

module Chats
  class Chat < ApplicationRecord
    self.table_name = "chats"

    # The id of a part of this chat's page: its messages, the link to older ones, a
    # day's separator. Per chat, because two chats can be on one page (tiles in the
    # workspace's own page) and what is sent to a chat's page finds its part by id.
    def part_id(part, on = nil)
      [ "chat", id, part, on ].compact.join("_")
    end

    MESSAGES_PER_PAGE = 50
    MAX_MESSAGES_PER_PAGE = 200

    belongs_to :tool
    has_many :read_receipts, class_name: "Chats::ReadReceipt", foreign_key: "chat_id", dependent: :destroy
    has_many :messages, class_name: "Chats::Message", foreign_key: "chat_id", inverse_of: :chat, dependent: :destroy

    validates :tool_id, uniqueness: { message: ->(_object, _data) { Translation.translate("already has a chat") } }

    # A page of messages, oldest first: the latest ones, or the ones just before
    # message id `before` when paging back. Answers the page and whether there
    # are older messages still. The page and the JSON API read the same method.
    def page_of_messages(before: nil, limit: MESSAGES_PER_PAGE)
      scope = messages.with_associations.recent
      scope = scope.before(messages.find(Integer(before, exception: false))) if before.present?

      page = scope.limit(limit + 1).to_a
      [ page.first(limit).reverse, page.size > limit ]
    end

    # The messages from a moment on (from the first without one), oldest first. Answers a
    # page of them and whether there are more: the next page is asked for from the moment
    # of the last one here.
    def messages_from(time, limit: MAX_MESSAGES_PER_PAGE)
      scope = messages.with_associations.chronological
      scope = scope.where(created_at: time..) if time

      page = scope.limit(limit + 1).to_a
      [ page.first(limit), page.size > limit ]
    end

    # The messages around one (a mention, a search hit): a few before it, and after it
    # as far as the newest, up to a page's worth. Answers the messages, whether there
    # are older ones, and whether there are newer ones than the page shows.
    def page_around(message, before: 25, after: MAX_MESSAGES_PER_PAGE)
      older = messages.with_associations.recent.before(message).limit(before + 1).to_a
      newer = messages.with_associations.chronological.after(message).limit(after + 1).to_a

      [ older.first(before).reverse + [ message ] + newer.first(after), older.size > before, newer.size > after ]
    end

    def participants
      User.where(id: tool.collaborators.select(:user_id))
    end

    # Your own messages are never unread for you, your agent's are.
    def unread_count_for(user)
      from_others = messages.not_written_by(user)
      receipt = read_receipts.includes(:last_read_message).find_by(user: user)
      return from_others.count if receipt.nil?

      if (last_read = receipt.last_read_message)
        from_others.after(last_read).count
      else
        from_others.where("chat_messages.created_at > ?", receipt.last_read_at).count
      end
    end

    def first_unread_message_for(user)
      receipt = read_receipts.includes(:last_read_message).find_by(user: user)
      return nil if receipt.nil?

      from_others = messages.not_written_by(user).chronological
      if (last_read = receipt.last_read_message)
        from_others.after(last_read).first
      else
        from_others.where("chat_messages.created_at > ?", receipt.last_read_at).first
      end
    end

    # Written in one statement: two tabs opening a chat for the first time both
    # found no receipt and both made one, and the second failed on the index.
    def mark_as_read_for!(user)
      last_message = messages.recent.first
      read_receipts.upsert(
        { user_id: user.id, last_read_message_id: last_message&.id, last_read_at: Time.current },
        unique_by: %i[chat_id user_id]
      )
      read_receipts.find_by!(user: user)
    end
  end
end
