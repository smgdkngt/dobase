# frozen_string_literal: true

module Tools
  module Chats
    # The chat form submits through Turbo and new messages arrive over the chat's
    # broadcast, so the browser only needs the error slot updated — cleared on
    # success, filled in on failure. Those use format.any rather than format.html
    # so the response keeps its Turbo Stream type.
    class MessagesController < ApplicationController
      include ToolScoped
      include TakesDropped
      announces_no_change :create, :update, :destroy

      restrict_in_demo only: :create, if: -> { Array(params.dig(:message, :files)).compact_blank.any? }

      # index pages the page itself back through the chat and answers a turbo
      # stream; the API reads the chat's own JSON, which already pages.
      allow_access_tokens except: %i[index edit]
      before_action :set_message, only: %i[show edit update destroy]
      before_action :ensure_author, only: %i[edit update]
      before_action :ensure_author_or_owner, only: :destroy

      # The page back through the chat: the messages just before params[:before]
      # go in above the ones already on the page, and the "load older" trigger
      # is replaced with one that asks for the page before this one.
      #
      # With params[:from] instead: the messages from that moment on, as the page
      # would draw them. An open chat whose line was down lays them beside its own.
      def index
        @chat = @tool.chat
        @first_unread_id = Integer(params[:first_unread_id], exception: false)
        return render_messages_from(params[:from]) if params.key?(:from)

        @messages, @has_more = @chat.page_of_messages(before: params[:before])

        render turbo_stream: [
          # The page already opens with this day's separator, above the message
          # this page ends at. The prepended page brings its own, in the right
          # place, so the old one goes first — removing it afterwards would take
          # the new one instead, since they share an id.
          remove_boundary_date_separator,
          turbo_stream.prepend(@chat.part_id(:messages), partial: "tools/chats/messages",
            locals: { messages: @messages, first_unread_id: @first_unread_id }),
          fold_boundary_message_into_its_group,
          turbo_stream.replace(@chat.part_id(:older_messages), partial: "tools/chats/older_messages",
            locals: { tool: @tool, messages: @messages, has_more: @has_more, first_unread_id: @first_unread_id })
        ].compact
      end

      # The message's own body, which is also how cancelling an edit puts the
      # text back where the form was.
      def show
      end

      # The form that takes the place of the body, for its author.
      def edit
      end

      def create
        @message = @tool.chat.messages.build(dropped ? {} : message_params)
        @message.user = current_user
        @message.take(dropped, base_url: request.base_url) if dropped

        respond_to do |format|
          if @message.save
            format.any { render_message_errors }
            format.json { render :show, status: :created }
          else
            format.any { render_message_errors(status: :unprocessable_entity) }
            format.json { render json: { errors: @message.errors.full_messages }, status: :unprocessable_entity }
          end
        end
      end

      def update
        respond_to do |format|
          if @message.update(edit_params.merge(edited_at: Time.current))
            # The message is broadcast to everyone in the chat, but the person
            # who edited it gets it back in the response too: their form has to
            # give way to the rewritten message even if the broadcast doesn't
            # reach them.
            format.any { render_message_errors(extra: turbo_stream.replace(@message, partial: "tools/chats/message", locals: { message: @message, is_continuation: @message.continuation? })) }
            format.json { render :show }
          else
            format.any { render_message_errors(status: :unprocessable_entity) }
            format.json { render json: { errors: @message.errors.full_messages }, status: :unprocessable_entity }
          end
        end
      end

      def destroy
        @message.destroy

        respond_to do |format|
          format.any { head :ok }
          format.json { head :no_content }
        end
      end

      private

      def render_messages_from(moment)
        time = Time.iso8601(moment) if moment.present?
        messages, has_more = @chat.messages_from(time)

        render partial: "tools/chats/messages_from", formats: :html,
          locals: { messages: messages, next_from: (messages.last.created_at if has_more), first_unread_id: @first_unread_id }
      rescue ArgumentError
        head :bad_request
      end

      # The message the page opened with was the first of its group, so it drew
      # its author's name and avatar. Now that the message before it is on the
      # page too, it may belong to that group after all, and is drawn again as
      # the continuation it is.
      def fold_boundary_message_into_its_group
        previous = @messages.last
        boundary = @tool.chat.messages.find_by(id: params[:before])
        return unless previous && boundary && boundary.id != @first_unread_id && helpers.chat_continuation?(previous, boundary)

        turbo_stream.replace(boundary, partial: "tools/chats/message",
          locals: { message: boundary, is_continuation: true })
      end

      def remove_boundary_date_separator
        date = @messages.last&.created_at&.to_date
        turbo_stream.remove(@chat.part_id(:date, date)) if date
      end

      def set_message
        @message = @tool.chat.messages.find(params[:id])
      end

      def ensure_author
        forbid _("Only the author can edit this message") unless @message.user == current_user
      end

      def ensure_author_or_owner
        unless @message.user == current_user || @tool.owned_by?(current_user)
          forbid _("Only the author or an owner can delete this message")
        end
      end

      def forbid(message)
        respond_to do |format|
          format.any { head :forbidden }
          format.json { render json: { error: message }, status: :forbidden }
        end
      end

      def message_params
        permitted = params.require(:message).permit(:body, :body_format, :reply_to_id, files: [])
        format_value = permitted.delete(:body_format).presence || params[:body_format]
        permitted[:body] = resolve_rich_text(permitted[:body], format_value) if permitted.key?(:body)
        permitted
      end

      # Only the body can be edited, and only when it's actually in the request:
      # reading params[:message][:body] straight through blanked the text of any
      # message whose update didn't mention it (a files-only message survives a
      # blank body, so nothing caught it).
      def edit_params
        permitted = params.require(:message).permit(:body, :body_format)
        format_value = permitted.delete(:body_format).presence || params[:body_format]
        permitted[:body] = resolve_rich_text(permitted[:body], format_value) if permitted.key?(:body)
        permitted
      end

      # Updates the error slot's contents with the message's current errors —
      # none on success, which is what clears a previous failed attempt's
      # message instead of leaving it stuck once the next send goes through.
      # turbo_stream.update (not replace): shared/error_flash renders no
      # element with the error slot's id itself (just a bare .flash
      # div, or nothing), so a replace would remove the slot from the page —
      # leaving nothing for a later failed send to target.
      def render_message_errors(status: :ok, extra: nil)
        errors = turbo_stream.update(
          @tool.chat.part_id(:form_errors),
          partial: "shared/error_flash",
          locals: { object: @message }
        )

        render turbo_stream: [ errors, extra ].compact, status: status
      end
    end
  end
end
