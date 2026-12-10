# frozen_string_literal: true

module Tools
  module Mails
    class BoardsController < ApplicationController
      include ToolScoped
      include MailConversation

      allow_access_tokens only: :show
      before_action :require_mail_account

      def show
        @mail_account = @tool.mail_account
        if request.format.html? && !access_token_request?
          @tool.collaborators.find_by(user: current_user)&.remember_mail_view!("board")
        end

        if panel_frame_request?
          load_open_conversation
          render :panel
          return
        end

        @board = ::Mails::Board.new(@mail_account, more: params[:more], limit: params[:limit])
        @columns = @board.columns
        if request.format.html? && !access_token_request?
          @account_labels = ::Mails::Label.account_names(@mail_account)
          load_open_conversation
        end
        @active_column = params[:column].to_s.presence_in(::Mails::Board::COLUMNS) ||
          open_column_key ||
          ::Mails::Board::COLUMNS.first
      end

      private

      def panel_frame_request?
        request.format.html? && turbo_frame_request? && request.headers["Turbo-Frame"] == helpers.mail_frame_id(@tool)
      end

      def load_open_conversation
        return if params[:open].blank?

        message = @mail_account.messages.find_by(id: params[:open])
        return unless message
        return if message.draft? && !message.trashed?

        load_conversation_detail(message, folder: params[:folder], from_board: true)
      end

      def open_column_key
        return unless @selected_message && @columns

        @columns.find { |column| column.conversations.any? { |card| card[:thread_id] == @selected_message.thread_id } }&.key
      end

      def require_mail_account
        return if @tool.mail_account

        respond_to do |format|
          format.html do
            if @tool.owned_by?(current_user)
              redirect_to new_tool_mails_account_path(@tool)
            else
              render "tools/account_not_connected"
            end
          end
          format.json { render json: { error: "Mail account not configured" }, status: :not_found }
        end
      end
    end
  end
end
