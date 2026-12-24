# frozen_string_literal: true

# A chat's messages reach its page over Turbo::StreamsChannel (`turbo_stream_from
# @chat`), which a gem brings and which only checks that the stream's name was
# signed by us. That name is printed in the page and never expires, so on its own
# anyone who once had the page, someone since removed from the chat among them,
# could keep listening. Here the channel also asks what the app's own channels ask:
# may this person open the tool? A stream is a single chat, or it is refused.
module TurboStreamsAccess
  extend ActiveSupport::Concern

  included do
    before_subscribe :refuse_without_tool_access
  end

  private
    def refuse_without_tool_access
      return if streamed_chat&.tool&.active? && streamed_chat.tool.accessible_by?(current_user)

      reject
      # Without this the channel's own `subscribed` would still run
      throw :abort
    end

    def streamed_chat
      return @streamed_chat if defined?(@streamed_chat)

      # The verifier raises on anything but a string, which a socket can send
      return @streamed_chat = nil unless params[:signed_stream_name].is_a?(String)

      gid = GlobalID.parse(verified_stream_name_from_params.to_s)
      @streamed_chat = (Chats::Chat.find_by(id: gid.model_id) if gid&.model_name == Chats::Chat.name)
    end
end
