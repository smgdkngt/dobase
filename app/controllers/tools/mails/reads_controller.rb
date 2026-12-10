# frozen_string_literal: true

module Tools
  module Mails
    class ReadsController < ApplicationController
      include ToolScoped

      allow_access_tokens
      before_action :set_message

      # POST /tools/:tool_id/mails/:mail_id/read
      # The message copies the change to the mail server itself
      def create
        @message.mark_as_read!
        respond_with_message
      end

      # DELETE /tools/:tool_id/mails/:mail_id/read
      # The page goes back to the folder: the open message would be marked read again by showing it
      def destroy
        @message.mark_as_unread!

        respond_to do |format|
          format.html do
            if params[:from] == "board"
              redirect_to tool_mails_board_path(@tool)
            else
              redirect_to tool_mails_path(@tool, folder: params[:folder].presence)
            end
          end
          format.json { render "tools/mails/message" }
        end
      end

      private

      def set_message
        @message = ::Mails::Message.where(account: @tool.mail_account).find(params[:mail_id])
      end

      def respond_with_message
        respond_to do |format|
          format.html { redirect_back fallback_location: tool_mails_path(@tool) }
          format.json { render "tools/mails/message" }
        end
      end
    end
  end
end
