# frozen_string_literal: true

module Tools
  module Mails
    class ArchivesController < ApplicationController
      include ToolScoped
      include NextMailNavigation

      allow_access_tokens
      before_action :set_message

      # POST /tools/:tool_id/mails/:mail_id/archive
      def create
        folder = params[:folder] || "inbox"
        next_msg = find_next_message(@message, folder)
        undoable(:unarchive, with_their_conversations([ @message ], folder: folder)) { account.archive(_1) }

        respond_to do |format|
          format.html do
            if params[:from] == "board"
              redirect_to tool_mails_board_path(@tool, column: params[:tab].presence), notice: _("Email archived.")
            else
              redirect_to_next_mail_or_fallback(next_msg, folder: folder, notice: _("Email archived."))
            end
          end
          format.json { render "tools/mails/message" }
        end
      end

      # DELETE /tools/:tool_id/mails/:mail_id/archive
      def destroy
        next_msg = find_next_message(@message, "archive")
        conversation = with_their_conversations([ @message ], folder: "archive")
        account.unarchive(conversation)
        # The copy in the server's archive folder left with the mail itself, which is shown
        @message = conversation.find { |message| message.persisted? && message.message_id == @message.message_id } if @message.destroyed?

        respond_to do |format|
          format.html do
            if params[:from] == "board"
              open_id = params[:open].present? ? @message&.id : nil
              redirect_to tool_mails_board_path(@tool, column: params[:tab].presence, open: open_id, folder: ("inbox" if open_id)), notice: _("Email unarchived.")
            else
              redirect_to_next_mail_or_fallback(next_msg, folder: "archive", notice: _("Email unarchived."))
            end
          end
          format.json { render "tools/mails/message" }
        end
      end

      private

      def set_message
        @message = ::Mails::Message.where(account: @tool.mail_account).find(params[:mail_id])
      end

      def account
        @tool.mail_account
      end
    end
  end
end
