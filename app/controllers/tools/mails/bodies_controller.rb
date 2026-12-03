# frozen_string_literal: true

module Tools
  module Mails
    class BodiesController < ApplicationController
      include ToolScoped

      before_action :set_message

      def show
        sanitized = view_context.mail_body_html(@message, fold_quote: ActiveModel::Type::Boolean.new.cast(params[:fold_quote]))
        render json: { srcdoc: view_context.mail_frame_document(sanitized, remote_content: true) }
      end

      private

      def set_message
        @message = ::Mails::Message.where(account: @tool.mail_account).find(params[:mail_id])
      end
    end
  end
end
