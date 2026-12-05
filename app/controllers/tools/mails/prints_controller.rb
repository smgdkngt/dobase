# frozen_string_literal: true

module Tools
  module Mails
    class PrintsController < ApplicationController
      include ToolScoped

      skip_after_action :track_last_visited_path

      layout "print"

      before_action :set_message

      def show
        @recipient_names = @mail_account.names_in([ @message ])
        @attachments = @message.listed_attachments
      end

      private

      def set_message
        @mail_account = @tool.mail_account
        raise ActiveRecord::RecordNotFound unless @mail_account

        @message = @mail_account.messages.find(params[:mail_id])
      end
    end
  end
end
