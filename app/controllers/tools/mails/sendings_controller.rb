# frozen_string_literal: true

module Tools
  module Mails
    # Mail sent off from the compose page waits a moment before it goes out (SendMailJob).
    # Undo in that moment takes it back: it's a draft again, and the compose page opens
    # with it as it was.
    class SendingsController < ApplicationController
      include ToolScoped

      # DELETE /tools/:tool_id/mails/:mail_id/sending
      def destroy
        account = @tool.mail_account
        unless account
          redirect_to tool_mails_path(@tool), alert: _("That can't be undone any more.")
          return
        end

        message = account.messages.find(params[:mail_id])
        folder = params[:folder].presence || "inbox"

        if message.take_back!
          # It left the server's Drafts when it was sent off: there it is again
          SyncDraftJob.perform_later(message.id)
          redirect_to new_tool_mail_path(@tool, draft_id: message.id, folder: folder, from: params[:from].presence, open: params[:open].presence)
        else
          fallback = params[:from] == "board" ? tool_mails_board_path(@tool, open: message.id, folder: folder) : tool_mail_path(@tool, message, folder: folder)
          redirect_back_or_to fallback, alert: _("Too late to undo: it's on its way.")
        end
      end
    end
  end
end
