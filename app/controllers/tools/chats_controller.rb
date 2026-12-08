# frozen_string_literal: true

module Tools
  class ChatsController < ApplicationController
    include ToolScoped

    allow_access_tokens

    def show
      @chat = @tool.chat

      respond_to do |format|
        format.html do
          @first_unread = @chat.first_unread_message_for(current_user) unless params[:message].present?
          @first_unread_id = @first_unread&.id
          @unread_count = @chat.unread_count_for(current_user)
          @participants = @chat.participants.order(:first_name, :last_name).to_a
          set_page_of_messages
          @chat.mark_as_read_for!(current_user)
          current_user.read_notifications_about!(records: [ @tool ], urls: [ tool_chat_path(@tool) ],
            types: %w[ChatMessageNotifier MentionNotifier])
        end
        # Reading through the API leaves the chat unread; POST /tools/:tool_id/chat/read marks it read.
        format.json { set_page_of_messages }
      end
    end

    private

    # The latest messages (before params[:before], when paging back), oldest first. With
    # params[:message], the messages around that one: what a mention or a search hit
    # leads to. When returning with unread messages older than the newest page, open
    # around the first unread so the New divider stays on the page. A message that is gone
    # (or another chat's) is the chat as it is now.
    def set_page_of_messages
      @focus = @chat.messages.with_associations.find_by(id: params[:message]) if params[:message].present?

      if @focus
        @messages, @has_more, @has_newer = @chat.page_around(@focus)
      else
        limit = (Integer(params[:limit], exception: false) || ::Chats::Chat::MESSAGES_PER_PAGE)
          .clamp(1, ::Chats::Chat::MAX_MESSAGES_PER_PAGE)

        @messages, @has_more = @chat.page_of_messages(before: params[:before], limit: limit)
        @has_newer = false

        if @first_unread && params[:before].blank? && @messages.none? { |m| m.id == @first_unread.id }
          if (unread = @chat.messages.with_associations.find_by(id: @first_unread.id))
            @messages, @has_more, @has_newer = @chat.page_around(unread)
          end
        end
      end
    end
  end
end
