# frozen_string_literal: true

module Tools
  module Mails
    class QuotesController < ApplicationController
      include ToolScoped

      skip_after_action :track_last_visited_path
      before_action :set_message

      def show
        if ActiveModel::Type::Boolean.new.cast(params[:excluded])
          render partial: "tools/mails/compose_answered", locals: { message: @message }
        else
          render partial: "tools/mails/compose_quote", locals: { quote: ::Mails::Quote.new(@message), open: true }
        end
      end

      private

      def set_message
        @message = ::Mails::Message.where(account: @tool.mail_account).not_draft.find(params[:mail_id])
      end
    end
  end
end
